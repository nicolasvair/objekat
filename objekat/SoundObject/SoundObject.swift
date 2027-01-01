import Foundation
import SwiftUI

// MARK: - An available plugin (the catalogue, not persisted)

struct AvailablePlugin: Identifiable {
    let id = UUID()
    let name: String
    let manufacturer: String
    let identifier: String
    let formatName: String
    /// True if the plugin is an instrument (AU MusicDevice / VSTi). Used by the 'virtual
    /// instruments' area of MIDI clips. NB: VST3s are currently all reported `false` (detecting the
    /// VSTi category is a later step).
    var isInstrument: Bool = false
    /// True if the plugin MAY be an ARA source (Melodyne): a pre-filter read from files alone, without
    /// loading any binary — the VST3 bundle's moduleinfo.json category "ARA Main Factory Class", else
    /// the string "ARA Main Factory" in its executable (false positives exist: RX, Ozone...). The real
    /// `hasARAExtension` is only known once the plugin is resolved, which `setARASource` does at
    /// placement (`OBJEngineCore.resolveARAPluginInfo`); a false positive is refused there.
    var isARA: Bool = false

    var displayName: String { name }
    var isBuiltIn: Bool { formatName == "TracktionInternal" }
    var formatLabel: String { ObjectPlugin.label(for: formatName) }
}

// MARK: - Stem

enum StemFormat: String, Codable, Equatable {
    case mono, stereo
}

/// `Equatable`: undo compares the live state to the snapshot so as to rebuild on the engine
/// side only what really changed (@see EditViewModel+UndoRedo).
struct Stem: Identifiable, Codable, Equatable {
    let id: UUID
    var name: String
    var colorIndex: Int
    /// A FREE colour, 0xRRGGBB: it wins over `colorIndex`. nil = the palette's.
    var colorHex: Int? = nil
    var format: StemFormat
    /// DECODE-ONLY: the bus level in dB of a file written before format 57 (@see StemFormat57). A stem has no level.
    var legacyGainDb: Float? = nil

    // The bus's FX chain (INC 2): the same fields as a SoundObject. The bus hosts a user chain through the same signal pipeline.
    var plugins: [ObjectPlugin] = []
    /// DECODE-ONLY: the pre / post FX trims of a file written before format 25 (`chainInGainDb` /
    /// `chainOutGainDb`). Never encoded, never read by anything but `LegacyGainMigration`, which turns a
    /// non-neutral one into a gain stage at load and zeroes it (plan_synoptic_rework D1).
    var legacyChainInGainDb: Float = 0
    var legacyChainOutGainDb: Float = 0

    /// Routing of the bus's output to the Main (master). true = the stem is summed into the main
    /// mix (the default and historical behaviour); false = the bus is detached from the master (it
    /// no longer contributes to the Main, and its VU stays readable). Not applicable to the Main.
    var routeToMain: Bool = true

    /// The pair of outputs of the card the bus leaves by, from 0 (format 58). The Main: nil = the first. Another stem: read
    /// only while `routeToMain` is false, nil = no output. Kept when the card does not have it (S-AUD-09).
    var outputPair: Int? = nil
    /// « Latence complexe »: the latency chosen, in samples; 0 = the card's, nil = the usual one (@see LatencyChoice). Kept
    /// while the option is off, and while the stem goes to the Main.
    var latency: Int? = nil

    /// Where the bus goes. For the Main, always a pair (`isMain` is the list's to say, @see EditViewModel.output(of:)).
    var output: StemOutput {
        get { routeToMain ? .main : outputPair.map(StemOutput.pair) ?? .none }
        set {
            routeToMain = newValue == .main
            if case .pair(let k) = newValue { outputPair = k } else { outputPair = nil }
        }
    }

    /// Bus mute: cuts the output of the stem (all of its objects at once), without
    /// touching the items' `isMuted` or the gain. The Main is not mutable (always false).
    var muted: Bool = false

    /// The bus's identity colour: taken from the palette dedicated to stems
    /// (`ObjekatPalette.stems`), distinct from the palette of custom object colours — a stem and a
    /// recoloured object are never confused.
    var color: Color { colorHex.map(ObjekatPalette.color(rgb:)) ?? ObjekatPalette.stem(colorIndex) }

    /// The same meaning as `SoundObject.needsChainCompile`: the bus's FX chain has to be compiled
    /// if it carries plugins.
    var needsChainCompile: Bool { !plugins.isEmpty }

    init(id: UUID, name: String, colorIndex: Int, colorHex: Int? = nil, format: StemFormat,
         plugins: [ObjectPlugin] = [],
         routeToMain: Bool = true, muted: Bool = false) {
        self.id = id; self.name = name; self.colorIndex = colorIndex; self.colorHex = colorHex; self.format = format
        self.plugins = plugins
        self.routeToMain = routeToMain; self.muted = muted
    }

    // Backwards-compatible decoding: absent FX fields (projects earlier than INC 2) ⇒ neutral values.
    enum CodingKeys: String, CodingKey {
        case id, name, colorIndex, colorHex, format, gainDb, plugins, chainInGainDb, chainOutGainDb, routeToMain, muted, outputPair, latency
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id            = try c.decode(UUID.self, forKey: .id)
        name          = try c.decode(String.self, forKey: .name)
        colorIndex    = try c.decode(Int.self, forKey: .colorIndex)
        format        = try c.decode(StemFormat.self, forKey: .format)
        colorHex      = try c.decodeIfPresent(Int.self, forKey: .colorHex)
        legacyGainDb  = try c.decodeIfPresent(Float.self, forKey: .gainDb)
        plugins       = try c.decodeIfPresent([ObjectPlugin].self, forKey: .plugins) ?? []
        legacyChainInGainDb  = try c.decodeIfPresent(Float.self, forKey: .chainInGainDb) ?? 0
        legacyChainOutGainDb = try c.decodeIfPresent(Float.self, forKey: .chainOutGainDb) ?? 0
        routeToMain   = try c.decodeIfPresent(Bool.self, forKey: .routeToMain) ?? true
        muted         = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        outputPair    = try c.decodeIfPresent(Int.self, forKey: .outputPair).flatMap { (0..<StemOutput.mostPairs).contains($0) ? $0 : nil }
        latency       = try c.decodeIfPresent(Int.self, forKey: .latency).flatMap { LatencyChoice.isValid($0) ? $0 : nil }
    }
    /// The legacy trims and the legacy gain are never written (they are gain stages, @see LegacyGainMigration, StemFormat57).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(colorIndex, forKey: .colorIndex)
        try c.encode(format, forKey: .format)
        try c.encodeIfPresent(colorHex, forKey: .colorHex)
        try c.encode(plugins, forKey: .plugins)
        try c.encode(routeToMain, forKey: .routeToMain)
        try c.encode(muted, forKey: .muted)
        try c.encodeIfPresent(outputPair, forKey: .outputPair)
        try c.encodeIfPresent(latency, forKey: .latency)
    }
}

// MARK: - An object's custom colour

/// A custom object colour: 16 deep hues, distinct from the stems' palette
/// (`ObjekatPalette.stems`) so that a recoloured object and the stem carrying it are never
/// visually confused. @see ObjekatPalette
enum ObjectColorPalette {
    static let count = 16
    static var palette: [Color] { ObjekatPalette.objects }
    static func color(at index: Int) -> Color {
        palette[((index % count) + count) % count]
    }
}

// MARK: - A plugin in an object's rack

/// Where a plugin's SIDECHAIN input comes from: the object (or stem) whose sound feeds it, tapped
/// after its fader and its window — what is heard of it. The route's validity is DERIVED, never
/// stored (@see BridgeScope, EditViewModel+Bridge): a key whose source is gone, or out of scope,
/// stays written and is silent. @see docs/plan_sidechain.md §5.9
struct SidechainSource: Codable, Equatable {
    var sourceID: UUID
}

// MARK: - ARA source (Melodyne)

/// The archive of what Melodyne has been told to do to ONE object: its notes, their pitch and time
/// corrections. Opaque (a proprietary blob of the plugin) and tiny next to audio. It is NOT the audio:
/// the audio stays the object's file. @see `ARASource`, docs/ara_melodyne_plan.md.
struct ARAArchive: Codable, Equatable {
    /// base64 of `storeObjectsForCopy` — the plugin's state for this object only.
    var data: String
    /// `araArchiveSourceID`: the hash of the file at capture time (the restore transposes it).
    var sourceID: String
    /// `araArchiveModID`.
    var modificationID: String
    /// The ARA factory's ID (`com.celemony.ara.…`): which plugin can read this archive.
    var documentArchiveID: String
    /// Size of the decoded blob, for reports and tests.
    var bytes: Int
}

/// An audio object played THROUGH an ARA plugin (Melodyne) instead of straight off its file: the
/// plugin is the object's SOURCE, ahead of the whole chain (trims, FX, fader, fades). One per
/// object, never linked, never in a bin. The plugin keeps TIME and PITCH of the object: speed,
/// reverse and loop are refused while it is there.
struct ARASource: Codable, Equatable {
    /// Unique id (a copy gets a NEW one — the engine's editor key and the id audit rely on it), the
    /// name, the VST3 identifier and the colour. `stateXML` stays nil: the state is `archive`.
    var plugin: ObjectPlugin
    /// nil = never captured (a fresh analysis at the next load).
    var archive: ARAArchive?

    /// The same source for ANOTHER object: a brand-new plugin id (never share an instance), the
    /// same archive. @see SoundObject.derivedCopy
    func copiedForNewObject() -> ARASource {
        var p = plugin
        p.id = UUID()
        p.linkGroupID = nil          // an ARA source is never linked
        p.detachedLinkGroupID = nil
        return ARASource(plugin: p, archive: archive)
    }
}

struct ObjectPlugin: Identifiable, Codable, Equatable {
    var id: UUID
    var name: String
    var manufacturer: String
    var identifier: String
    var formatName: String
    var isEnabled: Bool = true
    /// The plugin's full state (built-in params + an external binary state) serialised
    /// to XML. nil for projects earlier than v9.
    var stateXML: String? = nil
    /// The identity of the 'link' group: every `ObjectPlugin` sharing this same
    /// `linkGroupID` has its parameters synced. nil = an independent instance.
    var linkGroupID: UUID? = nil
    /// A link group LEFT, but rejoinable. Unlinking no longer loses the group's identity: we
    /// record it here. The link icon then stays shown, muted, and a click rejoins — the plugin
    /// adopting the group's settings (@see EditViewModel.relinkPlugin).
    /// Mutually exclusive with `linkGroupID`: a plugin is linked, detached, or neither.
    var detachedLinkGroupID: UUID? = nil
    /// Non-nil ⇒ this entry is NOT a plugin but a PARALLEL BLOCK (a rack).
    /// See [[synoptic-plugin-view-design]].
    var rack: PluginRack? = nil
    /// Non-nil ⇒ this entry is NOT a plugin but an FX LINK's BLOCK: this host's instances of a
    /// shared bin of plugins (@see FXLink). Mutually exclusive with `rack`.
    var fxBlock: FXLinkBlock? = nil
    /// THIS instance's identity colour, drawn at random on creation (an index into
    /// `ObjekatPalette.plugins`). It serves to recognise at a glance which card in the signal
    /// view goes with which plugin — its on/off, halo and link badge all derive from it
    /// (@see SynopticMapping.leaf). A LINKED copy (⌘) or a move inherits its source's colour
    /// (the same identity); an independent copy (⌥) or a fresh addition draws a new one at
    /// random.
    var colorIndex: Int = Int.random(in: 0..<ObjekatPalette.plugins.count)
    /// The object or stem keying this plugin's sidechain input (nil = none). Meaningful on a leaf
    /// plugin or an instrument only. Session format 19. @see SidechainSource
    var sidechain: SidechainSource? = nil
    /// Non-nil ⇒ this entry is NOT a plugin but the PLACE a send takes on the trunk: the point of the
    /// chain where the send towards `sendMarker.auxID` taps the signal. A third kind of container,
    /// beside `rack` and `fxBlock`, with no series of its own. Top level of `plugins` only. Session
    /// format 22. @see SendMarker, SoundObject.sendPosition(auxID:)
    var sendMarker: SendMarker? = nil
    /// What this plugin is fed when its input is ONE channel and the signal reaching it is stereo
    /// (@see MonoFold). Session format 28. A plugin record that carries no key (saved before the choice
    /// existed) plays `MonoFold.whenUnset` — the SUM since 21 October 2026, the one switch; a plugin MADE
    /// by this build is born `sum` (the `init`'s default), and every copy carries its source's value (copy
    /// sites pass `monoFold:`). Meaningless for a plugin with two inputs: kept, never read.
    var monoFold: MonoFold? = .sum
    /// Non-nil ⇒ this entry is NOT a plugin but a CHANNEL CHOICE written on a cable: the place in a series
    /// where the signal is reduced to its left channel, its right one or their sum (both sides). A fourth
    /// kind of container, beside `rack`, `fxBlock` and `sendMarker`, with no series of its own; its `id`
    /// is the key of its engine instance. Any series of a chain, never `instruments` nor a send's plugins.
    /// Session format 31. @see ChannelPick.swift
    var channelPick: ChannelPick? = nil

    /// The TRIMS around the plugin, in dB (nil = 0, neutral): a gain before it and a gain after it,
    /// which the editor bar's coupled gesture moves together (+n in, −n out) and the gain match sets
    /// (the output only). Not automatable; bypassed with the plugin. Session format 29.
    /// @see EditViewModel+Trims, OBJProbeMeasure.h
    var inputTrimDb: Float? = nil
    var outputTrimDb: Float? = nil
    /// The COMPENSATION, in dB (nil = 0): a third gain after the output trim, which the gain match
    /// sets and nothing else — the coupled gesture keeps it. ±24 dB, not automatable, bypassed with the
    /// plugin. Session format 30.
    var compensationDb: Float? = nil

    /// The trims as numbers (0 = neutral).
    var trims: (input: Float, output: Float) { (inputTrimDb ?? 0, outputTrimDb ?? 0) }
    var compensation: Float { compensationDb ?? 0 }
    var hasTrims: Bool { (inputTrimDb ?? 0) != 0 || (outputTrimDb ?? 0) != 0 || (compensationDb ?? 0) != 0 }

    init(id: UUID, name: String, manufacturer: String, identifier: String, formatName: String,
         isEnabled: Bool = true, stateXML: String? = nil,
         linkGroupID: UUID? = nil, detachedLinkGroupID: UUID? = nil,
         rack: PluginRack? = nil,
         fxBlock: FXLinkBlock? = nil,
         colorIndex: Int = Int.random(in: 0..<ObjekatPalette.plugins.count),
         sidechain: SidechainSource? = nil,
         sendMarker: SendMarker? = nil,
         monoFold: MonoFold? = .sum,
         channelPick: ChannelPick? = nil) {
        self.id = id
        self.name = name
        self.manufacturer = manufacturer
        self.identifier = identifier
        self.formatName = formatName
        self.isEnabled = isEnabled
        self.stateXML = stateXML
        self.linkGroupID = linkGroupID
        self.detachedLinkGroupID = detachedLinkGroupID
        self.rack = rack
        self.fxBlock = fxBlock
        self.colorIndex = colorIndex
        self.sidechain = sidechain
        self.sendMarker = sendMarker
        self.monoFold = monoFold
        self.channelPick = channelPick
    }

    /// The fold the engine plays (@see monoFold): no key = `MonoFold.whenUnset` (and, were that switch put
    /// back to the legacy graph, the left channel).
    var effectiveMonoFold: MonoFold { MonoFold.played(monoFold) ?? .left }

    /// This entry wearing `other`'s trims — the copies that rebuild a plugin field by field call it,
    /// so a copy, a paste, a link or a bake keeps what the editor bar set.
    func withTrims(of other: ObjectPlugin) -> ObjectPlugin {
        var p = self
        p.inputTrimDb = other.inputTrimDb
        p.outputTrimDb = other.outputTrimDb
        p.compensationDb = other.compensationDb
        return p
    }

    /// True if this entry represents a parallel block (and not a plain plugin).
    var isRack: Bool { rack != nil }

    var isLinked: Bool { linkGroupID != nil }
    /// The group this plugin belongs to, whether it is active in it or merely able to rejoin.
    var effectiveLinkGroupID: UUID? { linkGroupID ?? detachedLinkGroupID }
    var isBuiltIn: Bool { formatName == "TracktionInternal" }
    var formatLabel: String { Self.label(for: formatName) }
    var color: Color { ObjekatPalette.plugin(colorIndex) }

    static func label(for formatName: String) -> String {
        switch formatName {
        case "TracktionInternal": return "TE"
        case "AudioUnit":         return "AU"
        case "VST3":              return "VST3"
        default:                  return formatName
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, name, manufacturer, identifier, formatName, isEnabled, stateXML,
             linkGroupID, detachedLinkGroupID, rack, fxBlock, colorIndex, sidechain, sendMarker, monoFold,
             inputTrimDb, outputTrimDb, compensationDb, channelPick
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        manufacturer = try c.decode(String.self, forKey: .manufacturer)
        identifier = try c.decode(String.self, forKey: .identifier)
        formatName = try c.decode(String.self, forKey: .formatName)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        stateXML = try c.decodeIfPresent(String.self, forKey: .stateXML)
        linkGroupID = try c.decodeIfPresent(UUID.self, forKey: .linkGroupID)
        detachedLinkGroupID = try c.decodeIfPresent(UUID.self, forKey: .detachedLinkGroupID)
        rack = try c.decodeIfPresent(PluginRack.self, forKey: .rack)
        fxBlock = try c.decodeIfPresent(FXLinkBlock.self, forKey: .fxBlock)
        // Backwards compatibility: projects earlier than this identity colour → a random value,
        // stable from the first save that follows.
        colorIndex = try c.decodeIfPresent(Int.self, forKey: .colorIndex)
                        ?? Int.random(in: 0..<ObjekatPalette.plugins.count)
        sidechain = try c.decodeIfPresent(SidechainSource.self, forKey: .sidechain)
        sendMarker = try c.decodeIfPresent(SendMarker.self, forKey: .sendMarker)
        // No key = written before format 28 (or by a plugin that never had one): the LEFT channel, what
        // it sounded like — never the new default (@see monoFold).
        monoFold = try c.decodeIfPresent(MonoFold.self, forKey: .monoFold)
        channelPick = try c.decodeIfPresent(ChannelPick.self, forKey: .channelPick)
        inputTrimDb = try c.decodeIfPresent(Float.self, forKey: .inputTrimDb).flatMap { $0 == 0 ? nil : $0 }
        outputTrimDb = try c.decodeIfPresent(Float.self, forKey: .outputTrimDb).flatMap { $0 == 0 ? nil : $0 }
        compensationDb = try c.decodeIfPresent(Float.self, forKey: .compensationDb).flatMap { $0 == 0 ? nil : $0 }
    }
}

/// What a group takes (M-MID-46): sounds, or the notes of empty MIDI clips.
enum GroupType: String, Codable, CaseIterable {
    case audio, midi
}

// MARK: - Parallel block (rack)

/// The dB gain the engine treats as EXACT silence: it is the bottom of its range, and there
/// it outputs a zero rather than a very quiet −96 dB. The value pushed to the engine for a muted
/// branch — any lower value would be brought back here by its clamp, so we may as well say it.
let objGainSilenceDb: Float = -96.0

/// A persisted parallel block, carried by an `ObjectPlugin` (the `rack` field). Each branch is
/// a recursive SERIES chain: a branch can itself hold a rack entry (nesting). The recursion does not blow the value's size up
/// because it goes through an array (heap indirection).
struct PluginRack: Codable, Equatable {
    /// N series chains in parallel (split → branch → summed merge). N is free.
    var voices: [[ObjectPlugin]]
    /// The wet level per branch in dB (0 = unity). nil or short ⇒ 0 dB by default.
    /// Reserved for a later step (an ObjGain at the head of the branch on the engine side).
    var wetDb: [Float]? = nil
    /// Mute per branch: silences a branch without losing its gain. nil/short ⇒ not muted.
    var voiceMutes: [Bool]? = nil
    /// Non-nil ⇒ the branches of a MIDI clip's or a group's INSTRUMENTS, one entry per branch: does it hold one? Format 62.
    /// @see InstrumentBranches
    var instrumentSlots: [Bool]? = nil

    init(voices: [[ObjectPlugin]], wetDb: [Float]? = nil, voiceMutes: [Bool]? = nil, instrumentSlots: [Bool]? = nil) {
        self.voices = voices
        self.wetDb  = wetDb
        self.voiceMutes = voiceMutes
        self.instrumentSlots = instrumentSlots
    }
}

// MARK: - A send towards an aux

/// The send level considered to be -∞ (a silent send). At or below it, the send is
/// treated as off on the UI side and is not wired to the engine.
let sendMinDb: Float = -60.0
/// The level a send goes back to when the hand RESETS it: the signal view's level box (double click, ⌫),
/// the inspector's, the timeline Send tool's double click and its ⌫. ONE constant for all of them, so
/// that the doors cannot drift apart: a reset is -∞.
let sendResetDb: Float = sendMinDb
/// A send's gain ceiling (dB).
let sendMaxDb: Float = 6.0

/// Where a send takes its signal, when it is NOT written in the chain as a marker. Session format 22.
/// `end` is the default: the end of the chain. The third position, "in the chain", is not a case here: it
/// is a `SendMarker` entry of `plugins` (@see SoundObject.sendPosition(auxID:)). Whether the volume and the
/// pan act on what is taken is another question (`AuxSend.followsMix`): "before the fader" was a fourth
/// place until format 57, it is the end of the chain without following.
enum SendTapPoint: String, Codable, Equatable {
    case end, input
}

/// The place of a send on the trunk of its object's chain: a marker entry of `plugins`, named after the
/// aux it belongs to. One per (object, aux) at most; at the top level of the chain only.
struct SendMarker: Codable, Equatable {
    var auxID: UUID
}

/// A send from an object (clip or group) towards an AUX object, by its id. The level is in dB.
/// Routing and time gating are handled on the aux's side (its in/out window). Taken at the END of the
/// chain unless `tap` or a chain marker says otherwise (@see SoundObject.sendPosition(auxID:)).
/// `enabled` = the user's intent (the inspector's toggle); the level is remembered even when
/// off. The send is only audible/wired if `enabled && levelDb > sendMinDb`.
struct AuxSend: Codable, Equatable, Identifiable {
    var auxID: UUID
    var levelDb: Float = 0.0
    var enabled: Bool = true { didSet { if enabled { refusal = nil } } }
    /// Why a gesture put it off (a `BridgeScope.Refusal`; format 57, @see EditViewModel+RouteSettling): it stays off until
    /// somebody turns it on. Encoded only when there is one.
    var refusal: String? = nil
    /// Where the signal is taken when the chain holds no marker for this send. Encoded ONLY when it is
    /// not `.end`.
    var tap: SendTapPoint = .end
    /// The send follows the VOLUME and the PAN of its object, curves included, and those of every group
    /// between the object and the aux (M-MIX-14, S-MIX-16) — wherever it is taken. The window and the
    /// fades always act, this only cuts the volume and the pan. Always written (format 57): a send read without the key is
    /// older, and keeps its sound (@see init(from:), SoundObject.init(from:)).
    var followsMix: Bool = true
    /// The send's PLUGINS (INC 3, session format 23): a mini-chain processed on the send's copy, in
    /// this order, BEFORE the sender's window and fades (laid on the copy after them) and BEFORE `levelDb`. Leaves only
    /// (@see SendChain.sanitised). Encoded ONLY when non-empty: a session without any send plugin
    /// differs from its format-22 self by the version number alone. A copy of the object must
    /// freshen these ids like the chain's (@see SendChain.mapping) — never copy `sends` by value
    /// into a NEW object.
    var plugins: [ObjectPlugin] = []
    var id: UUID { auxID }

    /// True if the level is -∞ (≤ sendMinDb).
    var isSilent: Bool { levelDb <= sendMinDb }
    /// True if the send really has to be routed to the engine.
    var isRouted: Bool { enabled && !isSilent }

    init(auxID: UUID, levelDb: Float = 0.0, enabled: Bool = true, tap: SendTapPoint = .end,
         followsMix: Bool = true, plugins: [ObjectPlugin] = []) {
        self.auxID = auxID
        self.levelDb = levelDb
        self.enabled = enabled
        self.tap = tap
        self.followsMix = followsMix
        self.plugins = plugins
    }

    // Backwards-compatible decoding: `enabled` absent (old projects) ⇒ true; `tap` absent (or a value
    // this build does not know) ⇒ the end of the chain; `followsMix` absent (before format 57) ⇒ only what was
    // taken after the fader follows; `plugins` absent (every session before format 23) ⇒ none.
    enum CodingKeys: String, CodingKey { case auxID, levelDb, enabled, tap, followsMix, plugins, refusal }
    init(from decoder: Decoder) throws {
        let c   = try decoder.container(keyedBy: CodingKeys.self)
        auxID   = try c.decode(UUID.self, forKey: .auxID)
        levelDb = try c.decodeIfPresent(Float.self, forKey: .levelDb) ?? 0.0
        enabled = try c.decodeIfPresent(Bool.self,  forKey: .enabled) ?? true
        let place = (try? c.decodeIfPresent(String.self, forKey: .tap)) ?? nil      // "preFader": before format 57
        tap     = place.flatMap(SendTapPoint.init(rawValue:)) ?? .end
        followsMix = try c.decodeIfPresent(Bool.self, forKey: .followsMix) ?? (place != "input" && place != "preFader")
        refusal = enabled ? nil : (try? c.decodeIfPresent(String.self, forKey: .refusal)) ?? nil
        let read = try c.decodeIfPresent([ObjectPlugin].self, forKey: .plugins) ?? []
        plugins  = SendChain.sanitised(read)
        if plugins.count != read.count {
            NSLog("[SENDS] %d entry(ies) dropped from a send's plugins: a block, a bin or a marker may not sit on a send",
                  read.count - plugins.count)
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(auxID, forKey: .auxID)
        try c.encode(levelDb, forKey: .levelDb)
        try c.encode(enabled, forKey: .enabled)
        try c.encodeIfPresent(refusal, forKey: .refusal)
        if tap != .end { try c.encode(tap, forKey: .tap) }
        try c.encode(followsMix, forKey: .followsMix)
        if !plugins.isEmpty { try c.encode(plugins, forKey: .plugins) }
    }
}

// MARK: - MIDI note

/// One note of a MIDI clip. Timing in BEATS relative to the start of the clip (the
/// beats↔seconds conversion happens at the current tempo).
/// `pitch`/`velocity` over 0…127 (MIDI conventions).
struct MidiNote: Identifiable, Codable, Equatable {
    var id = UUID()
    var pitch: Int            // 0…127 (60 = middle C / C3)
    var startBeat: Double     // start, in beats from the start of the clip
    var lengthBeats: Double   // length, in beats
    var velocity: Int = 100   // 0…127
    /// A DISABLED note (format 51): kept in the model, drawn greyed, never pushed to the engine —
    /// so it is silent in playback, export and consolidation alike (the document's reading is the one
    /// door to the engine). Written only when true.
    var disabled: Bool = false
    /// Its own bend, pressure and timbre (MPE, format 60), heard when the clip's `mpe` is on. Written when not empty.
    var curves = MidiNoteCurves()
    /// Its height was set by hand in a clip that follows the reference: it keeps it (M-MID-43). Written only when true.
    var tuningDetached = false

    enum CodingKeys: String, CodingKey { case id, pitch, startBeat, lengthBeats, velocity, disabled, bend, pressure, timbre, tuningDetached }
    private static func key(_ kind: MidiNoteCurveKind) -> CodingKeys {
        switch kind {
        case .bend: return .bend
        case .pressure: return .pressure
        case .timbre: return .timbre
        }
    }
    init(id: UUID = UUID(), pitch: Int, startBeat: Double, lengthBeats: Double, velocity: Int = 100,
         disabled: Bool = false) {
        self.id = id; self.pitch = pitch; self.startBeat = startBeat
        self.lengthBeats = lengthBeats; self.velocity = velocity; self.disabled = disabled
    }
    init(from decoder: Decoder) throws {
        let c       = try decoder.container(keyedBy: CodingKeys.self)
        id          = try c.decodeIfPresent(UUID.self,   forKey: .id) ?? UUID()
        pitch       = try c.decode(Int.self,    forKey: .pitch)
        startBeat   = try c.decode(Double.self, forKey: .startBeat)
        lengthBeats = try c.decode(Double.self, forKey: .lengthBeats)
        velocity    = try c.decodeIfPresent(Int.self, forKey: .velocity) ?? 100
        disabled    = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
        tuningDetached = try c.decodeIfPresent(Bool.self, forKey: .tuningDetached) ?? false
        for kind in MidiNoteCurveKind.allCases {
            guard let flat = try c.decodeIfPresent([Double].self, forKey: Self.key(kind)) else { continue }
            curves[kind] = MidiNoteCurves.points(flat: flat, kind)
        }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(pitch, forKey: .pitch)
        try c.encode(startBeat, forKey: .startBeat)
        try c.encode(lengthBeats, forKey: .lengthBeats)
        try c.encode(velocity, forKey: .velocity)
        if disabled { try c.encode(true, forKey: .disabled) }
        if tuningDetached { try c.encode(true, forKey: .tuningDetached) }
        for kind in MidiNoteCurveKind.allCases where !curves[kind].isEmpty {
            try c.encode(MidiNoteCurves.flat(curves[kind]), forKey: Self.key(kind))
        }
    }
}

// MARK: - SoundObject

/// `Equatable` (synthesised, RECURSIVE over `kind.group(children:)`): undo uses it to leave
/// untouched on the engine side any subtree identical between the live state and the snapshot.
/// Equality therefore has to cover EVERYTHING that gets pushed to the engine — which holds as
/// long as each field stays stored here (including `plugins[].stateXML`, captured on both sides
/// by `currentSnapshot()`). @see EditViewModel+UndoRedo.
struct SoundObject: Identifiable, Codable, Equatable {
    var id: UUID
    var startTime: Double
    var duration: Double
    var lane: Int
    var volume: Float
    var pan: Float
    var fadeIn: Double
    var fadeOut: Double
    /// The SHAPE of each fade — a family AND how far it bends (@see FadeCurve). Independent per
    /// edge: one commonly wants a hollowed entry and a bulged exit. Straight for everything made
    /// before 9 September 2026, and for everything one never shapes.
    var fadeInCurve:  FadeCurve = .linear
    var fadeOutCurve: FadeCurve = .linear
    var isMuted: Bool
    var stemID: UUID?
    var plugins: [ObjectPlugin]
    /// The virtual instruments (AU/VSTi) of a MIDI clip or a group, ahead of the `plugins` FX; empty on anything else. Several
    /// play in parallel, each through its own branch (@see InstrumentBranches, the only door to change them).
    var instruments: [ObjectPlugin] = [] { didSet { if !instruments.isEmpty { becomeMIDIGroup() } } }
    /// What a GROUP takes (M-MID-46), format 62. Read through `isMIDIGroup`; meaningless on anything else. Chosen once, when
    /// the group is made (`init`: MIDI when it holds nothing but empty MIDI clips) or read from an older file (`init(from:)`),
    /// then by hand — an instrument or a MIDI input laid on it makes it MIDI by itself.
    var groupType: GroupType = .audio
    /// DECODE-ONLY: the pre / post FX trims of a file written before format 25 (`chainInGainDb` /
    /// `chainOutGainDb`). Never encoded, never read by anything but `LegacyGainMigration`, which turns a
    /// non-neutral one into a gain stage at load and zeroes it (plan_synoptic_rework D1).
    var legacyChainInGainDb: Float = 0
    var legacyChainOutGainDb: Float = 0
    // The gain the DRAWN waveform follows (the fader + the serial gain stages): `drawnGain(offBins:)`,
    // in GainStage.swift (@see GainStageDisplay).
    var label: String?
    /// A custom colour (an index into `ObjectColorPalette.palette`), independent of the stem —
    /// assignable through the context menu on a clip / MIDI clip / group / aux. `nil` = no colour
    /// of its own, and the object keeps only its stem's colour. See `customColor` below.
    var colorIndex: Int?
    /// A FREE custom colour, 0xRRGGBB (the context menu's seven base colours, or one the hand added).
    /// When present it wins over `colorIndex`; `setObjectColor` writes the one and clears the other,
    /// so an object never carries both. A project written before it only has `colorIndex` — the old
    /// pastel — and keeps it (no migration). Written as "#RRGGBB" (format 24).
    var colorHex: Int?
    /// Post-fader sends towards AUX objects (clips and groups can send;
    /// an aux carries no sends, it only receives).
    var sends: [AuxSend]
    var baseBPM: Double?
    /// A MIDI clip whose editing piano roll is unfolded INLINE (it reserves a band of sub-lanes
    /// under the clip, like an expanded group). False for everything else. Pure UI (no engine
    /// effect) but persisted so as to reopen the project in the same state.
    var pianoRollOpen: Bool = false
    /// THIS object's automation curves, one per parameter. The invariant 'no point = no
    /// automation': an entry with no point is never stored (@see AutomationLane). The points' times
    /// are RELATIVE to the start of the object (@see AutomationPoint).
    var automation: [AutomationLane] = []
    /// The parameters RECENTLY TOUCHED on this object, the most recent at the head — the memory the
    /// 'future automation' row comes out of (@see pendingAutomationParam). 'Touching' = setting the
    /// parameter's value, by any path: the timeline's or the signal view's fader/pan, a chain trim,
    /// a send level, a knob in a plugin's editor (built-in or AU/VST).
    ///
    /// PERSISTED, and that is a choice: keeping it in the model leaves `automationRows` /
    /// `automationSpan` as PURE MODEL computed properties, so that all the layout that reads them
    /// (`expandedSpan`, `laneEntries`, `automationBandRect`, the wheel monitor) knows nothing of
    /// this tracking's existence. Holding it on the view-model's side would mean passing the
    /// pending parameter into every one of those sites. It is also the same class of decision as
    /// `automationOpen`, already persisted: reopening a project must reopen the same band.
    ///
    /// Bounded by `automationTouchMemory`: it is a 'what I have just done', not a history.
    var automationTouchOrder: [ParamRef] = []
    /// An object whose AUTOMATION band is unfolded inline (it reserves a band of sub-lanes, like an
    /// expanded group or a piano roll). For a GROUP, that band REPLACES the display of the children
    /// while it is open — a design decision: you look either at the content or at the curves, never
    /// at both tangled together. Pure UI (no engine effect) but persisted so as to reopen the
    /// project in the same state.
    var automationOpen: Bool = false
    /// THIS object's markers — points, never regions: a region only exists in the marker band (M-EXP-09).
    /// Their times are RELATIVE to the start of the object, exactly like an automation point and
    /// for the same reason: moving the object, changing its lane or trimming its right edge then
    /// costs nothing. The gestures that DO move the origin of that frame, or the material itself
    /// (a left trim, the right half of a cut, a reverse, a varispeed, a ripple), rebase them
    /// through the same five transformations as the curves (@see Array where Element == Marker).
    var markers: [Marker] = []
    /// The comments laid in THIS group's band (@see TimelineComment) — meaningful for a group only,
    /// empty everywhere else. Like the children they ride with the group: `startTime` ABSOLUTE edit
    /// time, `lane` a base row of the group's own frame (0 = the first row under it). A trim of the
    /// group's edge leaves them where they stand; a move or a copy of the group carries them; a cut
    /// gives each one, whole, to the side where it starts. The engine knows nothing of them.
    var comments: [TimelineComment] = []
    var kind: Kind
    /// The SIZE in bytes of the source file, as it was when the clip was laid down. Only a `.clip`
    /// has one; nil everywhere else, and nil for every session written before format 14.
    ///
    /// It exists for ONE job: departing two candidates that carry the same name when a broken link
    /// is repaired from a folder. Relinking onto the WRONG file is worse than leaving it missing —
    /// a missing file says so in red, a wrong one is silent — so the size is what lets a sweep
    /// prefer the `bell.wav` that is really this one. It lives at the TOP LEVEL rather than inside
    /// `.clip` on purpose: adding a parameter there would touch every construction site of the
    /// case, about twenty of them, for a field only the relink reads.
    var fileSize: Int64? = nil
    /// Which channel(s) of a STEREO clip are heard: both (`.lr`, the default), the left alone, the
    /// right alone, or their mono sum — on both sides. A playback choice, non-destructive, per clip.
    /// Meaningful only for a `.clip` of exactly two channels (@see `ClipChannels`, and
    /// `EditViewModel.setChannelMode`, which refuses anything else); `.lr` everywhere else, and
    /// for every session written before format 18.
    ///
    /// TOP LEVEL, like `fileSize`, for the same reason: `.clip` has about twenty construction
    /// sites and only a few of them care. What follows from that is the rule to remember — every
    /// site that rebuilds a clip FIELD BY FIELD must carry it (`derivedCopy` does, and the copies
    /// that start from `var n = o` get it for free); a site that forgets turns the clip back into
    /// a plain LR one without a word.
    var channelMode: ChannelMode = .lr
    /// Non-nil ⇒ the object's audio is played THROUGH an ARA plugin (Melodyne) — session format 20.
    /// Meaningful only for a `.clip` that is not a consolidated instance (@see `ARAEligibility`).
    ///
    /// TOP LEVEL, like `channelMode`, for the same reason (about twenty construction sites of
    /// `.clip`) and the same rule: every site that rebuilds a clip FIELD BY FIELD must carry it
    /// (`derivedCopy` does, with a NEW plugin id; the copies that start from `var n = o` inherit
    /// the SAME id, which `EditViewModel.copiedARASource(of:)` must then replace).
    var araSource: ARASource? = nil
    /// Set on the PICTURE object of an imported video (a `.clip` whose `filePath` is the movie): no
    /// engine clip, no chain, no sound (@see VideoFacet). TOP LEVEL like `araSource`: `derivedCopy`
    /// carries it (a cut half, a copy, a paste are still pictures). nil for everything else, and not
    /// written then — session format 37.
    var video: VideoFacet? = nil
    /// The IMAGE effects of a picture or of a group (the synoptic's Image mode), in series. A group's
    /// apply to every picture inside it, after the picture's own. Written only when not empty — format 44.
    var videoEffects: [VideoEffect] = []
    /// The card input a recording zone listens to — session format 33. Meaningful only for a GROUP:
    /// a group with an input is a "recording zone" the transport's record button fills with takes
    /// (@see docs/plan_enregistrement_audio.md). Keyed by channel number, not by device, so a
    /// project opened on another card falls back on the same numbers; an input the card does not
    /// have is shown "absent" and the assignment is kept.
    ///
    /// TOP LEVEL, like `araSource`, and the same rule: `derivedCopy` carries it (a cut half, a
    /// duplicate, a paste in the project all keep listening to the same input), and
    /// `CrossProjectImport` clears it (another project's card is not this one's).
    var recordInput: InputRef? = nil
    /// The MIDI input a recording zone listens to — session format 35 (rec3-midi). SEPARATE from and exclusive
    /// of `recordInput` (a zone has one source; `recordSource`). A MIDI zone's INSTRUMENT is `instruments`
    /// (written under the key `zoneInstruments` for a group): since format 36 a group's instrument sits on its
    /// container and plays the empty MIDI clips below it, takes included. TOP LEVEL like `recordInput`: `derivedCopy` carries it, `CrossProjectImport` clears it.
    var recordMidiInput: MidiInputRef? = nil { didSet { if recordMidiInput != nil { becomeMIDIGroup() } } }
    /// What a new take does to the takes already in this recording zone — session format 34. nil = the
    /// default, `.mute` (the previous takes crossing the window are muted at the press); `.add` = they
    /// stay audible. Meaningful only for a group with a `recordInput`. Stored as ABSENT for the default
    /// (`RecordTakeMode.stored`). TOP LEVEL and carried like `recordInput`: `derivedCopy` keeps it
    /// (a duplicate of a zone keeps its way of taking), `CrossProjectImport` clears the INPUT, not this.
    var recordTakeMode: RecordTakeMode? = nil
    /// TRANSIENT, never written: the rows an EMPTY zone keeps open while it records through a loop, for the passes
    /// already finished (a zone with takes gets them from its children, which go down). 0 outside a recording.
    var recordGhostLanes: Int = 0
    /// The window of a MIDI take on the shared sequence of a recording made through a loop — session format 37
    /// (@see `MidiSequenceWindow`). nil = a classic clip, which is nearly every clip. TOP LEVEL, on a `.midiClip`
    /// only. The clip's notes hold only its window; the window resolves again when its edges move; the first
    /// edit of its notes drops this field (the `midiNotes` setter), and a reference whose `signature` no longer
    /// matches the notes the clip holds is dead (`liveMidiSequence`). `derivedCopy` keeps it for a copy that
    /// holds the same notes, `CrossProjectImport` drops it (the sequence lives in the origin project).
    var midiSequence: MidiSequenceRef? = nil

    /// The expressions of a MIDI clip (controllers, pitch bend, pressures), beside its notes — session format 54
    /// (@see `MidiExpressions`). Written through `setMidiExpressions` by an edit, which detaches a take like an edit of
    /// its notes does. Empty on everything else.
    var midiExpressions: [MidiExpressionLane] = []

    /// A MIDI clip whose notes play their own curves, each on its channel — session format 60 (@see `MidiNoteCurves`).
    /// Off, everything goes out on channel 1 and the curves stay in the notes, silent.
    var mpe: Bool = false
    /// What an MPE clip is to the tuning of the project (M-MID-39, 40); nil = free. @see `ReferenceTuning`.
    var tuningRole: TuningRole? = nil

    /// An EDIT of the expressions: a take of a recording through a loop becomes a classic clip.
    mutating func setMidiExpressions(_ lanes: [MidiExpressionLane]) {
        guard isMIDI else { return }
        midiExpressions = lanes.filter { !$0.points.isEmpty }.sorted { $0.kind < $1.kind }
        midiSequence = nil
    }

    /// `midiSequence` while it still holds: the clip has not been edited, nor rebuilt by a site that does not
    /// know about sequences, since it was resolved. The one reading the writer and the trim doors go through.
    var liveMidiSequence: MidiSequenceRef? {
        guard let ref = midiSequence, case .midiClip(let notes, _) = kind, ref.matches(notes) else { return nil }
        return ref
    }

    /// A group that takes the notes of empty MIDI clips, never a sound (M-MID-07). A sub-group of one is MIDI as well,
    /// whatever it says itself (@see GroupInstrumentRule.isMIDI). Never an instance of a consolidated object: it is a sound.
    var isMIDIGroup: Bool { isGroup && !isConsolidateInstance && (groupType == .midi || !instruments.isEmpty) }

    /// Makes this group MIDI, and its sub-groups with it. Nothing on any other object.
    mutating func becomeMIDIGroup() {
        guard isGroup, groupType != .midi else { return }
        setMIDIType()
    }

    private mutating func setMIDIType() {
        groupType = .midi
        guard case .group(var children, let expanded) = kind, children.contains(where: \.isGroup) else { return }
        for i in children.indices where children[i].isGroup { children[i].setMIDIType() }
        kind = .group(children: children, isExpanded: expanded)
    }

    /// May `self` go into a MIDI group: empty MIDI clips, and groups of nothing else, at any depth (M-MID-07)?
    var fitsInMIDIGroup: Bool {
        if isConsolidateInstance { return false }
        switch kind {
        case .clip, .aux:             return false
        case .midiClip:               return instruments.isEmpty
        case .group(let children, _): return instruments.isEmpty && recordInput == nil && children.allSatisfy(\.fitsInMIDIGroup)
        }
    }

    /// The type a group made of `children` is born with (M-MID-46).
    static func bornType(of children: [SoundObject]) -> GroupType {
        func holdsClip(_ o: SoundObject) -> Bool {
            if case .group(let c, _) = o.kind { return c.contains(where: holdsClip) }
            return o.isMIDI
        }
        return children.allSatisfy(\.fitsInMIDIGroup) && children.contains(where: holdsClip) ? .midi : .audio
    }

    /// The type of a group written before format 62 (M-MID-50): MIDI with an instrument or a MIDI input, its sub-groups too. A
    /// MIDI input over content that forbids it goes, and the group is audio.
    private mutating func settleLegacyGroupType() {
        guard case .group(let children, _) = kind else { return }
        if !instruments.isEmpty { setMIDIType(); return }
        guard recordMidiInput != nil else { groupType = .audio; return }
        if children.allSatisfy(\.fitsInMIDIGroup) { setMIDIType() } else { recordMidiInput = nil; groupType = .audio }
    }

    /// What this group listens to when it records: its card input, or its MIDI input (nil = not a zone).
    var recordSource: RecordSource? {
        get {
            if let r = recordInput { return .audio(r) }
            if let m = recordMidiInput { return .midi(m) }
            return nil
        }
        set {
            recordInput = nil
            recordMidiInput = nil
            switch newValue {
            case .audio(let r)?: recordInput = r
            case .midi(let m)?: recordMidiInput = m
            case nil: break
            }
        }
    }
    /// Non-nil ⇒ this placement is an INSTANCE of a consolidated object: its `kind` reads the current wave
    /// of the definition `EditViewModel.consolidateDefinitions[consolidateID]`. Everything else (position,
    /// fades, gain/pan, the plugins belonging to THIS placement) stays independent — only the deep
    /// content is shared by every instance. See EditViewModel+Consolidate.
    var consolidateID: UUID? = nil
    /// An AUX or GROUP marked 'infinite': no more start/end, it spans the WHOLE project and becomes
    /// a 'normal' processing bus (a reverb live from the start to the end, say). Not applicable to
    /// clips/MIDI (always false). One infinite per lane (see EditViewModel).
    var isInfinite: Bool = false
    /// True ⇒ the CONTENT (a clip's source range, the span of a group's children) repeats for as
    /// long as the object's window goes beyond that natural content, instead of leaving silence.
    /// Not applicable to an aux (it has no content of its own). @see [[loop-item-plan]]
    var loopEnabled: Bool = false
    /// The IN/OUT bounds of the repeating pattern, in SECONDS LOCAL TO THE OBJECT (0 = its own
    /// `startTime`, the same reference as `duration`) — NOT the file/beats reference the engine
    /// expects, the conversion happening at sync time (@see EditViewModel.syncLoopRange). `nil`
    /// while the loop has never been turned on: they are set once, on turning it on, to the size the
    /// object had THEN (`[0, duration]`) — and then FROZEN: resizing the object afterwards does not
    /// move them again (otherwise stretching would reshape the pattern instead of repeating it).
    /// Adjustable afterwards through the IN/OUT markers (dragged inside the block) or
    /// `object.set_loop_range`. For an AUDIO CLIP only, they may go beyond `[0, duration]` — a
    /// 'sampler-style' loop point, past what is visible. @see [[loop-item-plan]]
    var loopRangeStart: Double? = nil
    var loopRangeEnd: Double? = nil
    /// A GROUP's own tempo (M-TMP-13): what its content follows instead of the map above. `origin`, its bar 1, is in ABSOLUTE
    /// time like the children: whatever carries the content carries it (@see shiftContent), and trimming the head leaves it.
    var ownTempo: TempoFrame? = nil
    /// Only on the content a consolidated object was rendered from: what it was counted in (M-TMP-18), absolute too.
    var countedIn: TempoFrame? = nil
    /// The length a slowed-down clip gave up against its neighbour (@see HeldLength).
    var heldLength: HeldLength? = nil

    /// True if this object is an instance of a consolidated object (baked, tied to a definition).
    var isConsolidateInstance: Bool { consolidateID != nil }
    /// True if the object CAN be made infinite (an aux or a group only).
    var canBeInfinite: Bool { isAux || isGroup }
    /// True if the object CAN be looped: an audio clip, reversed or under a speed curve included (M-GRP-10,
    /// @see ClipReading), a group NOT infinite (an infinite one has no window left — nothing to go beyond), or a
    /// MIDI clip. @see [[loop-item-plan]]
    var canLoop: Bool {
        if isClip { return true }
        if isGroup { return !isInfinite }
        return isMIDI
    }

    /// The natural span (in timeline seconds) of a group's content: the envelope of its direct
    /// children, from the start of the earliest to the end of the latest. `nil` if not a group or
    /// with no child. It is the period of its loop, exactly as `fileDuration - sourceOffset` is for
    /// a clip — the engine computes the same envelope in C++.
    /// The loop's IN/OUT bounds in seconds LOCAL TO THE BLOCK (0 = `startTime`, the same reference
    /// as `duration`) — what display and interaction (markers, dragging) want, block pixels
    /// obliging. It is ALSO the storage reference, for EVERY kind: the conversion to the engine's
    /// reference (the file for a clip, beats for MIDI, edit seconds for a group) happens at sync
    /// time only (@see EditViewModel.clipLoopFileBounds). For a
    /// while this getter converted file→local for clips while the rest of the code already stored
    /// local: the markers landed off (and a round trip through dragging shifted the loop by one
    /// `sourceOffset` each time). `nil` if the loop is not active or has no bounds set.
    /// @see [[loop-item-plan]]
    var loopMarkerLocalRange: (start: Double, end: Double)? {
        guard loopEnabled, let s = loopRangeStart, let e = loopRangeEnd, e > s else { return nil }
        return (s, e)
    }

    /// The loop's IN/OUT bounds as they are SHOWN and grabbed (seconds local to the block): the first
    /// cycle whose IN lies at or after the left edge (@see LoopRetrim.displayShift), or — a crop
    /// leaving no boundary inside the block — the cycle that crosses it, pinned onto its edges
    /// (@see LoopRetrim.markerFrame). Equal to `loopMarkerLocalRange` whenever IN is already inside the
    /// block. For the markers ONLY — the waveform's fold and the engine read the stored bounds.
    /// `nil` if the loop is not active.
    var loopMarkerFrame: LoopRetrim.MarkerFrame? {
        guard let r = loopMarkerLocalRange else { return nil }
        return LoopRetrim.markerFrame(start: r.start, end: r.end, duration: duration)
    }

    /// The markers' positions as they are drawn and grabbed (`loopMarkerFrame` applied: pinned onto
    /// the block's edges when the crop leaves no cycle boundary inside it).
    var loopMarkerDisplay: (start: Double, end: Double)? {
        guard let r = loopMarkerLocalRange, let f = loopMarkerFrame else { return nil }
        return LoopRetrim.markerPositions(start: r.start, end: r.end, frame: f, duration: duration)
    }

    /// The musical times of a MIDI clip counted again, the seconds they stand for not moving
    /// (@see EditViewModel.steady). Masked notes and expressions follow like the others.
    mutating func scaleMidiBeats(by ratio: Double) {
        guard case .midiClip(var notes, let length) = kind else { return }
        for i in notes.indices { notes[i].startBeat *= ratio; notes[i].lengthBeats *= ratio; notes[i].curves.scale(by: ratio) }
        kind = .midiClip(notes: notes, lengthBeats: length * ratio)
        midiExpressions = midiExpressions.map { lane in
            var l = lane
            for i in l.points.indices { l.points[i].beat *= ratio }
            return l
        }
    }

    /// The musical times of a MIDI clip rewritten one by one, masked ones included: `f` says where a crotchet of the clip goes.
    mutating func mapMidiBeats(_ f: (Double) -> Double) {
        guard case .midiClip(var notes, let length) = kind else { return }
        for i in notes.indices {
            let a = notes[i].startBeat, from = f(a)
            notes[i].lengthBeats = f(a + notes[i].lengthBeats) - from
            notes[i].startBeat = from
            notes[i].curves.mapTimes { f(a + $0) - from }
        }
        kind = .midiClip(notes: notes, lengthBeats: f(length))
        for l in midiExpressions.indices {
            for p in midiExpressions[l].points.indices { midiExpressions[l].points[p].beat = f(midiExpressions[l].points[p].beat) }
        }
    }

    /// The inverse of `loopMarkerLocalRange` — the identity since storage IS local, kept as a single
    /// point of passage should a kind ever store things differently.
    /// @see [[loop-item-plan]]
    func loopRangeFromLocal(start: Double, end: Double) -> (start: Double, end: Double) {
        (start, end)
    }

    var groupContentSpan: Double? {
        guard case .group(let children, _) = kind, !children.isEmpty else { return nil }
        let start = children.map(\.startTime).min()!
        let end = children.map { $0.startTime + $0.duration }.max()!
        return end > start ? end - start : nil
    }
    /// True if the object really is an infinite bus (the flag set AND a compatible type).
    var isInfiniteBus: Bool { isInfinite && canBeInfinite }
    /// The instant an automation point's `t = 0` stands for: the object's start, or the TIMELINE's
    /// zero for an infinite bus, whose band starts there whatever start it keeps from its bounded
    /// life. The one definition the engine push, the live reading, the band and the time gestures
    /// read (audit 2026-11-16 #1: the band drew from 0 while the engine played from `startTime`).
    /// @see EditViewModel.setObjectInfinite, which shifts the points when the origin changes.
    var automationOrigin: Double { isInfiniteBus ? 0 : startTime }
    /// The marks one sees, in the marks' own frame. That frame is the object's START for every kind —
    /// an infinite bus included, whose stored start does not move while it is infinite — so only the
    /// bounds change: an infinite bus shows its marks over the whole timeline, not inside the window
    /// it keeps hidden from its bounded life.
    var markerWindow: ClosedRange<Double> {
        isInfiniteBus ? -startTime ... .infinity : 0 ... max(0, duration)
    }
    /// False for a mark waiting behind an edge: kept, but neither drawn, grabbed nor snapped to.
    func showsMarker(at t: Double) -> Bool {
        t >= markerWindow.lowerBound - 1e-9 && t <= markerWindow.upperBound + 1e-9
    }
    /// The object's own colour as 0xRRGGBB: the free colour if it has one, otherwise the old pastel
    /// its `colorIndex` points at. nil = none (the stem's).
    var customColorRGB: Int? {
        if let colorHex { return colorHex }
        if let colorIndex { return ObjekatPalette.objectHex(colorIndex) }
        return nil
    }
    var customColor: Color? {
        guard let rgb = customColorRGB else { return nil }
        return ObjekatPalette.color(rgb: rgb)
    }
    /// The colour as stored (the free one first), for the menu's ring and the API.
    var colorValue: ObjectColorValue? {
        if let h = colorHex { return .hex(h) }
        return colorIndex.map(ObjectColorValue.index)
    }
    /// True if the NAME written on the object's band must be white: the band's own colour, drawn at
    /// the shared opacity over its white base, is dark. Always false with no colour of its own.
    func bandWantsLightInk(selected: Bool) -> Bool {
        guard let rgb = customColorRGB else { return false }
        return ObjectColorChoice.prefersLightInk(rgb, alpha: ObjectColorChoice.bandOpacity(selected: selected))
    }
    /// True if the object's FX chain has something to compile on the engine side: plugins (a gain
    /// stage included — since format 25 the old start/end trims are gain stages, plugins like any).
    ///
    /// A send's marker alone does NOT count: with no plugin and no trim there is no chain to order a
    /// send in, and a send placed "in the chain" of an empty chain taps exactly the signal the fader
    /// receives (docs/plan_sends_rework.md §A.d).
    ///
    /// A send that CARRIES plugins does (INC 3): the compile owns the content of every mini-chain,
    /// and an object whose only plugins sit on a send would otherwise never instantiate them.
    var needsChainCompile: Bool {
        plugins.contains(where: { !$0.isChainMarker })
            || sends.contains { !$0.plugins.isEmpty }
    }

    /// Whether the Aux tool lays send buttons on this block: every object does, an AUX only once it
    /// SENDS (it holds at least one send entry — made from "Send to…" in the signal view). With none
    /// it stays bare, since an aux that sends is a rare use that must not clutter the tool; the last
    /// send removed, the buttons go. Read by the offer (`sendToolAuxes`), the three sites of the timeline
    /// and the hit-test, so that the display and the gesture agree.
    var showsSendButtons: Bool { !isAux || !sends.isEmpty }

    // MARK: Kind

    indirect enum Kind: Codable, Equatable {
        case clip(filePath: String, sourceOffset: Double, fileDuration: Double,
                  speedRatio: Double, isReversed: Bool)
        case group(children: [SoundObject], isExpanded: Bool)
        /// AUX = a 'receive-only' object: no file, it receives sends, and has a window
        /// (start/end) plus fades and plugins (reverb/delay) like a clip.
        case aux
        /// MIDI CLIP: no audio file; it hosts a virtual instrument (SoundObject's `instruments`
        /// field) at the head of the chain and carries notes (in beats). `lengthBeats` = the clip's
        /// musical length (its timeline length in seconds stays `duration`, at the current tempo).
        case midiClip(notes: [MidiNote], lengthBeats: Double)

        private enum CodingKeys: String, CodingKey {
            case type, filePath, sourceOffset, fileDuration, speedRatio, isReversed
            case children, isExpanded
            case notes, lengthBeats
        }

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .clip(let fp, let so, let fd, let sr, let rev):
                try c.encode("clip", forKey: .type)
                try c.encode(fp,  forKey: .filePath)
                try c.encode(so,  forKey: .sourceOffset)
                try c.encode(fd,  forKey: .fileDuration)
                try c.encode(sr,  forKey: .speedRatio)
                try c.encode(rev, forKey: .isReversed)
            case .group(let children, let isExpanded):
                try c.encode("group", forKey: .type)
                try c.encode(children,   forKey: .children)
                try c.encode(isExpanded, forKey: .isExpanded)
            case .aux:
                try c.encode("aux", forKey: .type)
            case .midiClip(let notes, let lengthBeats):
                try c.encode("midiClip", forKey: .type)
                try c.encode(notes,       forKey: .notes)
                try c.encode(lengthBeats, forKey: .lengthBeats)
            }
        }

        init(from decoder: Decoder) throws {
            let c    = try decoder.container(keyedBy: CodingKeys.self)
            let type = try c.decode(String.self, forKey: .type)
            switch type {
            case "clip":
                self = .clip(
                    filePath:     try c.decode(String.self, forKey: .filePath),
                    sourceOffset: try c.decodeIfPresent(Double.self, forKey: .sourceOffset) ?? 0.0,
                    fileDuration: try c.decodeIfPresent(Double.self, forKey: .fileDuration) ?? 0.0,
                    speedRatio:   try c.decodeIfPresent(Double.self, forKey: .speedRatio)   ?? 1.0,
                    isReversed:   try c.decodeIfPresent(Bool.self,   forKey: .isReversed)   ?? false
                )
            case "group":
                self = .group(
                    children:   try c.decodeIfPresent([SoundObject].self, forKey: .children) ?? [],
                    isExpanded: try c.decodeIfPresent(Bool.self, forKey: .isExpanded) ?? false
                )
            case "aux":
                self = .aux
            case "midiClip":
                self = .midiClip(
                    notes:       try c.decodeIfPresent([MidiNote].self, forKey: .notes) ?? [],
                    lengthBeats: try c.decodeIfPresent(Double.self, forKey: .lengthBeats) ?? 4.0
                )
            default:
                throw DecodingError.dataCorruptedError(forKey: .type, in: c,
                    debugDescription: "Unknown type: \(type)")
            }
        }
    }

    // MARK: Computed

    /// The name shown everywhere — the list, the four places a block's name is drawn, the menus.
    ///
    /// A NAME SOMEBODY TYPED ALWAYS WINS: `label` is checked first and nothing below is reached.
    /// What follows is only ever the fallback for an object nobody has named, and the two that
    /// used to answer with their own KIND ("Group", "MIDI") now answer with their CONTENT, which
    /// is the only thing that tells one of them from the next in a project that has thirty.
    var displayName: String {
        if let l = label { return l }
        switch kind {
        case .clip(let fp, _, _, _, _):
            return (fp as NSString).lastPathComponent
        case .group:
            let composed = composedGroupName
            // An EMPTY group has nothing to be named after, and "" is not a name: it falls back
            // on the word for the kind, which is exactly the case that word is right for.
            return composed.isEmpty ? L("object.kind.group") : composed
        case .aux:
            return L("object.kind.aux")
        case .midiClip:
            // A MIDI clip is named after the instrument that sounds it — which is what one calls
            // it out loud anyway. Cropped by the same rule, so a long AU name cannot run over the
            // band: one part, hence the whole budget for it.
            guard let instrument = instruments.first?.name,
                  !instrument.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return L("object.kind.midi")
            }
            return ComposedName.truncated(instrument, to: ComposedName.totalBudget)
        }
    }

    /// A group's name, built from what it holds: `Kick + Snare + Hat`.
    ///
    /// Read from the HIGHEST lane downwards — lane 0 is the top row — because that is the order
    /// the eye takes a stack of lanes in, and a name that listed its children in storage order
    /// would describe an arrangement nobody sees.
    ///
    /// The sort is TOTAL on purpose, and it is the same trap `soundListRows` carries a comment
    /// about: `sort` is not stable in Swift, so two children on one lane at one instant would
    /// swap places between two recomputations and the group would rename itself for nothing.
    /// Lane, then instant, then the stored order settles it for good.
    ///
    /// Recursive by construction: a child group answers with its OWN composed name, so a nest of
    /// groups reads from the inside out. The depth is bounded by the budget — a nested name is
    /// cropped to its share like any other part, so the recursion cannot produce a long string by
    /// going deep, only by going wide, and `maxItems` bounds the width.
    var composedGroupName: String {
        guard case .group(let children, _) = kind, !children.isEmpty else { return "" }
        let ordered = children.enumerated().sorted { a, b in
            if a.element.lane != b.element.lane { return a.element.lane < b.element.lane }
            if a.element.startTime != b.element.startTime { return a.element.startTime < b.element.startTime }
            return a.offset < b.offset
        }
        return ComposedName.from(ordered.map { $0.element.displayName })
    }

    var isAux: Bool { if case .aux = kind { return true }; return false }
    var isGroup: Bool { if case .group = kind { return true }; return false }
    var isMIDI: Bool { if case .midiClip = kind { return true }; return false }
    var isClip: Bool { if case .clip = kind { return true }; return false }
    /// The picture of an imported video: a `.clip` with no sound and no engine clip (@see VideoFacet).
    /// The ONE question every door that would act on a clip's sound asks first.
    var isPicture: Bool { video != nil && consolidateID == nil }
    /// A clip that shows an image: a picture, or a consolidated instance whose content shows one (M-VID-08), which has
    /// a sound as well.
    var showsPicture: Bool { video != nil }
    /// The movie the image is read from: the file of a picture, the one beside its wave for an instance.
    var pictureFilePath: String { consolidateID == nil ? filePath : Self.consolidatePicturePath(forWave: filePath) }
    static func consolidatePicturePath(forWave path: String) -> String {
        (path as NSString).deletingPathExtension + ".mov"
    }
    /// A clip that has a file to PLAY (not a picture): what the engine, the waveform, the plugins, the
    /// sends and the gain act on.
    var isSoundClip: Bool { isClip && !isPicture }

    /// The audio files a group's composite draws (@see GroupWaveformDrawing.expand): every
    /// descendant `.clip` at ANY depth, minus pictures, empty paths, and anything MUTED (a muted
    /// clip, or a muted subgroup with everything under it — exactly what `expand` leaves out).
    /// Order of first appearance, no duplicates. The caller passes the ROOT group's `children`:
    /// the root itself is not filtered on its own mute (a muted group is drawn greyed on its own
    /// block and still needs its peaks). The time window is deliberately NOT applied — it loads
    /// everything audible, not only what is visible (`load` is idempotent).
    static func compositeAudioPaths(_ children: [SoundObject]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        func walk(_ objs: [SoundObject]) {
            for o in objs where !o.isMuted {
                switch o.kind {
                case .clip:
                    let fp = o.filePath
                    if !o.isPicture, !fp.isEmpty, seen.insert(fp).inserted { out.append(fp) }
                case .group(let sub, _):
                    walk(sub)
                case .midiClip, .aux:
                    continue
                }
            }
        }
        walk(children)
        return out
    }

    /// The roundness of the block's corners in the timeline. Defined here, on the model, because
    /// three places depend on it and have to agree: rendering (`SoundBlockView`, `GroupBlockView`),
    /// the hovered editing zones, and the link halos — a halo drawn at a different radius from its
    /// block is seen immediately (clipped corners).
    var blockCornerRadius: Double {
        if isAux || isGroup { return 20 }
        return 4
    }

    /// The MIDI clip's notes (empty for the other types). The setter only applies to a `.midiClip`.
    var midiNotes: [MidiNote] {
        get { if case .midiClip(let n, _) = kind { return n }; return [] }
        // Every write of the notes is an EDIT: the take becomes a classic clip (copy on first edit — the notes
        // it holds are its own from now on; nothing is written back to the sequence nor to the other takes).
        set { if case .midiClip(_, let len) = kind { kind = .midiClip(notes: newValue, lengthBeats: len); midiSequence = nil } }
    }
    /// The MIDI clip's musical length (beats); 0 for the other types.
    var midiLengthBeats: Double {
        get { if case .midiClip(_, let len) = kind { return len }; return 0 }
        set { if case .midiClip(let n, _) = kind { kind = .midiClip(notes: n, lengthBeats: newValue) } }
    }

    /// A compact volume / pan / speed summary shown next to the name on the timeline.
    /// Only what differs from the default (0 dB, centre, ×1) is shown, so as to avoid noise;
    /// speed means nothing for a group. The same conventions as the inspector.
    var timelineMetaSummary: String {
        var parts: [String] = []
        if volume <= -96 { parts.append("-∞ dB") }
        else if abs(volume) >= 0.05 {
            // A tenth only when the volume holds one (the fine ⇧ steps).
            parts.append(abs(volume - volume.rounded()) < 0.05 ? "\(Int(volume.rounded())) dB" : String(format: "%.1f dB", volume))
        }
        if abs(pan) >= 0.01 {
            parts.append(pan < 0 ? "L\(Int((-pan * 100).rounded()))" : "R\(Int((pan * 100).rounded()))")
        }
        if case .clip = kind, abs(speedRatio - 1.0) >= 0.01 {
            parts.append(String(format: "×%.2f", speedRatio))
        }
        return parts.joined(separator: " · ")
    }

    // Clip accessors (used by SoundBlockView without changing that view)
    var filePath: String {
        guard case .clip(let fp, _, _, _, _) = kind else { return "" }
        return fp
    }
    var sourceOffset: Double {
        get { guard case .clip(_, let so, _, _, _) = kind else { return 0 }; return so }
        set {
            guard case .clip(let fp, _, let fd, let sr, let rev) = kind else { return }
            kind = .clip(filePath: fp, sourceOffset: newValue, fileDuration: fd, speedRatio: sr, isReversed: rev)
        }
    }
    var fileDuration: Double {
        guard case .clip(_, _, let fd, _, _) = kind else { return 0 }
        return fd
    }
    var fileName: String {
        switch kind {
        case .clip(let fp, _, _, _, _): return (fp as NSString).lastPathComponent
        case .group: return "Groupe"
        case .aux: return "Aux"
        case .midiClip: return "MIDI"
        }
    }
    var speedRatio: Double {
        guard case .clip(_, _, _, let sr, _) = kind else { return 1.0 }
        return sr
    }
    var isReversed: Bool {
        guard case .clip(_, _, _, _, let rev) = kind else { return false }
        return rev
    }

    /// Source content still available BEFORE the window's left edge, in TIMELINE seconds (so
    /// already divided by the speed): how much room there is to open the edge leftwards.
    /// `.infinity` for anything with no source file (a group, an aux, MIDI) or no known length.
    /// In reverse, the window runs back up the source range: what bounds the opening on the left
    /// is then the material located AFTER the range (@see ClipReading).
    var contentRoomBefore: Double {
        guard case .clip(_, let so, let fd, let sr, let rev) = kind, fd > 0 else { return .infinity }
        // A LOOPING clip has no edge on the left either: opening it shows the previous repeats of
        // the pattern, which is anchored (@see ClipReading.window); only the floor at 0 bounds it
        // (@see ZeroFloor.trimLimit). The mirror of `contentRoomAfter`.
        if loopEnabled { return .infinity }
        if let w = speedCurveWarp {
            // Under a speed curve: the time the material beyond the edge takes at the speed the
            // curve holds there (its plateau before the first point, @see SpeedWarp).
            let span = w.source(at: duration)
            return max(0, -w.time(atSource: rev ? -(fd - so - span) : -so))
        }
        let sp = max(sr, 0.0001)
        return max(0, rev ? (fd - so - duration * sp) : so) / sp
    }

    /// The right-hand counterpart of `contentRoomBefore`: material available AFTER the right edge,
    /// in timeline seconds. The two margins swap when the clip is reversed.
    /// `loopEnabled`: no more edge — the material repeats endlessly (@see [[loop-item-plan]]).
    var contentRoomAfter: Double {
        guard case .clip(_, let so, let fd, let sr, let rev) = kind, fd > 0 else { return .infinity }
        if loopEnabled { return .infinity }
        if let w = speedCurveWarp {
            let span = w.source(at: duration)
            return max(0, w.time(atSource: span + max(0, rev ? so : (fd - so - span))) - duration)
        }
        let sp = max(sr, 0.0001)
        return max(0, rev ? so : (fd - so - duration * sp)) / sp
    }

    // Group accessors
    var childLaneCount: Int {
        guard case .group(let children, let isExpanded) = kind else { return 0 }
        let base = max(1, recordGhostLanes, SoundObject.occupiedLanes(children))
        return isExpanded ? base + 1 : base
    }

    /// How many sub-lanes an unfolded MIDI clip's piano roll takes (≈ 2 octaves).
    static let pianoRollLaneSpan = 2

    /// How many display lanes are reserved UNDER this object by an area unfolded inline:
    /// an expanded group's children, OR the piano-roll band of an open MIDI clip.
    /// Generalises the old 'group + childLaneCount' logic, to which MIDI adds itself.
    var expandedSpan: Int {
        if automationOpen { return automationSpan }
        if case .group = kind, isExpanded { return childLaneCount }
        if showsPianoRollInline { return Self.pianoRollLaneSpan }
        return 0
    }

    /// True if this MIDI clip really is showing its piano roll INLINE. The exact counterpart of
    /// `showsChildrenInline` for MIDI: opening the automation band hides the piano roll without
    /// folding it — the two cannot occupy the same band.
    var showsPianoRollInline: Bool { isMIDI && pianoRollOpen && !automationOpen }

    /// True if this group really is showing its children INLINE. Distinct from `isExpanded`: an
    /// expanded group switched to automation mode keeps its `isExpanded` (it will find it again on
    /// closing the band) but no longer shows its children — its band is taken by the curves. Every
    /// LAYOUT site (display lanes, band background, the target group of a drop) has to test this
    /// and not `isExpanded`, otherwise they name children that are no longer on screen.
    var showsChildrenInline: Bool {
        if case .group(_, let expanded) = kind { return expanded && !automationOpen }
        return false
    }

    /// The rows of the automation band, in display order: one per parameter actually automated,
    /// plus ONE 'future automation' row — the parameter one is about to automate, still without a
    /// point. So a band is almost never empty: it always offers somewhere to lay the first point,
    /// as long as one free parameter remains.
    var automationRows: [ParamRef] {
        var rows: [ParamRef] = []
        for lane in automation where !lane.points.isEmpty {
            if !rows.contains(lane.param) { rows.append(lane.param) }
        }
        if let pending = pendingAutomationParam, !rows.contains(pending) { rows.append(pending) }
        return rows
    }

    /// The parameter of the 'future automation' row: THE LAST parameter touched on this object,
    /// and it alone — the head of `automationTouchOrder`, never the next one.
    ///
    /// That is the whole rule, and it holds in three beats: you touch a parameter, its row opens;
    /// you lay a point on it, it becomes an automation and NOTHING more is offered; you touch
    /// another parameter, a new row opens. Going down the touch memory to offer at once a parameter
    /// set earlier gave the impression that the application was choosing a target on our behalf.
    ///
    /// Falling back on the fader only plays on a BLANK band (no curve, no touch remembered): a
    /// freshly opened band does have to offer something.
    ///
    /// nil as soon as there is nothing to offer — and that is a normal state, not a lack: the band
    /// then shows real curves only.
    var pendingAutomationParam: ParamRef? {
        if let touched = automationTouchOrder.first {
            guard resolvesAutomationTarget(touched), !hasAutomationPoints(touched) else { return nil }
            return touched
        }
        guard automation.isEmpty else { return nil }
        return Self.fallbackAutomationOrder(self).first { resolvesAutomationTarget($0) }
    }

    /// The fallback order for a BLANK band (a reopened project, a new object): the fader first — it
    /// is the parameter one automates nine times out of ten.
    private static func fallbackAutomationOrder(_ obj: SoundObject) -> [ParamRef] {
        [.volume, .pan] + obj.sends.map { .send(auxID: $0.auxID) }
    }

    /// True if this parameter carries at least one point on this object.
    func hasAutomationPoints(_ ref: ParamRef) -> Bool {
        automation.contains { $0.param == ref && !$0.points.isEmpty }
    }

    /// True if the named target STILL exists on this object. A touch memory outlives what it names:
    /// you remove a plugin, you cut a send, and its `ParamRef` stays in `automationTouchOrder`.
    /// Offering a row for a plugin that has gone would display 'plugin ?'.
    func resolvesAutomationTarget(_ ref: ParamRef) -> Bool {
        switch ref {
        case .volume, .pan:
            return true
        case .speed:
            return canAutomateSpeed || hasSpeedCurve
        case .chainInGain, .chainOutGain:
            // Decodable only (a pre-25 file), never produced: the migration moved them onto gain
            // stages, and nothing in the engine answers them any more.
            return false
        case .send(let auxID):
            return sends.contains { $0.auxID == auxID }
        case .videoEffect(let effectID, let key):
            guard let e = VideoEffectChain.find(effectID, in: videoEffects), !e.isContainer else { return false }
            return e.params.contains { $0.key == key }
        case .plugin(let pluginKey, _):
            return Self.containsPlugin(pluginKey, in: plugins)
                || Self.containsPlugin(pluginKey, in: instruments)
                || holdsSendPlugin(pluginKey)
        }
    }

    /// True if `pluginKey` is a plugin of one of this object's SENDS (the third root, @see SendChain).
    func holdsSendPlugin(_ pluginKey: UUID) -> Bool {
        sends.contains { $0.plugins.contains { $0.id == pluginKey } }
    }

    /// True if this automation target, carried by the ROOT of this subtree, is BAKED IN when the
    /// object is rendered to a wave — that is, if its carrier goes into the render.
    ///
    /// It is not a choice but an observation about the engine: the render bypasses the TAIL of the
    /// target object's chain — fader, pan, trims, window and fades — precisely because they stay
    /// live on the baked clip (@see renderObjectToFileAsync, `bypassTail`), and it does not catch
    /// the sends (the aux lives outside the rendered submix), hence their being carried over to the
    /// placement. What is left is the root's USER FX: those really are rendered into the file, and a
    /// curve driving them has finished its work — it is heard in the wave.
    ///
    /// `resolvesAutomationTarget` sorts it out on its own for a `.plugin`: a curve aiming at a
    /// plugin ABSENT from this subtree cannot be baked into it. That is exactly the case of a curve
    /// laid on a plugin BELONGING to the instance (added over the baked content) while its content
    /// is open for editing — it belongs to the instance and has to follow it.
    func automationTargetIsBakedIntoRender(_ ref: ParamRef) -> Bool {
        if case .videoEffect = ref { return resolvesAutomationTarget(ref) }   // drawn into the consolidated image
        // The speed of a clip is how it READS its file: heard in the wave, it must not be applied a second time.
        if ref == .speed { return true }
        guard case .plugin(let pluginKey, _) = ref else { return false }
        // A plugin laid ON A SEND is not rendered: the send is carried over to the placement with its
        // plugins, and a curve driving one of them stays alive there, like the send's level curve.
        if holdsSendPlugin(pluginKey) { return false }
        return resolvesAutomationTarget(ref)
    }

    /// The subtree as it is written into a shared object's sidecar — that is, the DEFINITION, what
    /// is common to every instance.
    ///
    /// The rule, in one sentence: an automation laid on an object INSIDE the group is part of the
    /// definition (shared by every instance, baked into the wave at bake time); an automation laid
    /// on the GROUP ITSELF belongs to THAT instance alone and applies ON TOP of the bake. The root
    /// is precisely the layer the render leaves live: that is where an instance has a life of its
    /// own, as it has its gain, its pan and its sends.
    ///
    /// Hence SHARING and not amputation: the root's curves the render carries away (its user FX's
    /// parameters) stay in the sidecar, otherwise reopening the object to edit it would find the FX
    /// but no longer their curves, and the re-bake would produce a different sound. The others leave
    /// with the instance (@see automationSurvivingBake) — the two pieces are glued back together on
    /// opening (@see EditViewModel.openConsolidate).
    ///
    /// The invariant that follows, and which has to be preserved: re-editing then re-baking a
    /// definition does not wipe out a rendered instance's own automation.
    var asConsolidateDefinition: SoundObject {
        let rootSendsCarryPlugins = sends.contains { !$0.plugins.isEmpty }
        guard !automation.isEmpty || !automationTouchOrder.isEmpty || rootSendsCarryPlugins else { return self }
        var copy = self
        // The ROOT's sends belong to the instance (the placement keeps them, @see SoundObject.consolidateStage):
        // the definition must not hold a second copy of their plugins — same ids as the placement's,
        // which a re-bake materialising the sidecar beside it would hand to the engine twice.
        if rootSendsCarryPlugins { copy.sends = SendChain.strippingPlugins(sends) }
        copy.automation = automation.filter { automationTargetIsBakedIntoRender($0.param) }
        // The 'last parameter touched' memory: pure interface convenience, and belonging to whoever
        // touched it. It has no business in a shared definition.
        copy.automationTouchOrder = []
        return copy
    }

    /// The root's curves that survive being rendered to a wave: those whose carrier stays live on
    /// the baked clip. The exact complement of what `asConsolidateDefinition` keeps — the same boundary,
    /// read from the other side.
    var automationSurvivingBake: [AutomationLane] {
        automation.filter { !$0.points.isEmpty && !automationTargetIsBakedIntoRender($0.param) }
    }

    /// Looks a plugin up by id, the branches of parallel blocks included.
    static func containsPlugin(_ key: UUID, in plugins: [ObjectPlugin]) -> Bool {
        for p in plugins {
            if p.isContainer {
                if p.childSeries.contains(where: { containsPlugin(key, in: $0) }) { return true }
            } else if p.id == key {
                return true
            }
        }
        return false
    }

    /// Remembers a touch: the parameter moves to the head of `automationTouchOrder`. A no-op if it
    /// is already there — by far the most frequent case (dragging a fader calls this on every
    /// frame) and it must cost nothing and not mark the project as modified.
    /// Returns true if the order moved.
    @discardableResult
    mutating func recordAutomationTouch(_ ref: ParamRef) -> Bool {
        if automationTouchOrder.first == ref { return false }
        automationTouchOrder.removeAll { $0 == ref }
        automationTouchOrder.insert(ref, at: 0)
        if automationTouchOrder.count > Self.automationTouchMemory {
            automationTouchOrder.removeLast(automationTouchOrder.count - Self.automationTouchMemory)
        }
        return true
    }

    /// The depth of the touch memory. Enough that promoting a few rows in a row goes on offering
    /// the parameters touched before; little enough to stay a 'recently' and not a log.
    static let automationTouchMemory = 8

    /// The height of the automation band, in display lanes: one row = one lane.
    /// A group that has its own tempo adds its « Tempo » row, the last one.
    var automationSpan: Int { max(1, automationRows.count + (ownTempo == nil ? 0 : 1)) }

    /// How many display lanes a list of children takes (excluding the drop lane),
    /// allowing for expanded subgroups that take several rows.
    /// Consistent with `EditViewModel.buildLaneEntries`'s `extraAbove`.
    static func occupiedLanes(_ children: [SoundObject]) -> Int {
        // O(N log N): the span of each child is read ONCE, and `extraAbove` is a prefix sum over
        // the lanes. It used to `filter` the whole array per child — N² copies of a large struct,
        // paid at every frame with a few hundred pieces in one group.
        var spanOfLane: [Int: Int] = [:]
        var spans: [Int] = []
        spans.reserveCapacity(children.count)
        for child in children {
            let s = child.expandedSpan
            spans.append(s)
            spanOfLane[child.lane, default: 0] += s
        }
        var above: [Int: Int] = [:]
        var running = 0
        for lane in spanOfLane.keys.sorted() {
            above[lane] = running
            running += spanOfLane[lane] ?? 0
        }
        var maxBottom = 0
        for (i, child) in children.enumerated() {
            let top    = child.lane + (above[child.lane] ?? 0)
            let height = 1 + spans[i]
            maxBottom  = max(maxBottom, top + height)
        }
        return maxBottom
    }
    var isExpanded: Bool {
        guard case .group(_, let e) = kind else { return false }
        return e
    }

    // MARK: Init

    init(id: UUID = UUID(), startTime: Double, duration: Double, lane: Int,
         volume: Float = 0.0, pan: Float = 0.0,
         fadeIn: Double = 0.0, fadeOut: Double = 0.0,
         fadeInCurve: FadeCurve = .linear, fadeOutCurve: FadeCurve = .linear,
         isMuted: Bool = false, stemID: UUID? = nil,
         plugins: [ObjectPlugin] = [], instruments: [ObjectPlugin] = [],
         label: String? = nil, colorIndex: Int? = nil, colorHex: Int? = nil,
         sends: [AuxSend] = [], baseBPM: Double? = nil,
         consolidateID: UUID? = nil,
         pianoRollOpen: Bool = false,
         automation: [AutomationLane] = [],
         automationTouchOrder: [ParamRef] = [],
         isInfinite: Bool = false,
         loopEnabled: Bool = false,
         loopRangeStart: Double? = nil,
         loopRangeEnd: Double? = nil,
         markers: [Marker] = [],
         comments: [TimelineComment] = [],
         channelMode: ChannelMode = .lr,
         kind: Kind) {
        self.id         = id
        self.startTime  = startTime
        self.duration   = duration
        self.lane       = lane
        self.volume     = volume
        self.pan        = pan
        self.fadeIn     = fadeIn
        self.fadeOut    = fadeOut
        self.fadeInCurve  = fadeInCurve
        self.fadeOutCurve = fadeOutCurve
        self.isMuted    = isMuted
        self.stemID     = stemID
        self.plugins    = plugins
        self.instruments = instruments
        self.label      = label
        self.colorIndex = colorIndex
        self.colorHex   = colorHex
        self.sends      = sends
        self.baseBPM    = baseBPM
        self.consolidateID = consolidateID
        self.pianoRollOpen  = pianoRollOpen
        self.automation     = automation
        self.automationTouchOrder = automationTouchOrder
        self.isInfinite     = isInfinite
        self.loopEnabled    = loopEnabled
        self.loopRangeStart = loopRangeStart
        self.loopRangeEnd   = loopRangeEnd
        self.markers    = markers
        self.comments   = comments
        self.channelMode = channelMode
        self.kind       = kind
        if case .group(let children, _) = kind { groupType = instruments.isEmpty ? Self.bornType(of: children) : .midi }
    }

    // MARK: Derived copy

    /// A 'derived' copy: a new object inheriting ALL of `self`'s mix / routing / identity
    /// attributes (volume, pan, mute, stem, label, colour, sends, baseBPM, chain gains, sound
    /// object link, detached attributes), with geometry / fades / kind supplied by the caller. A
    /// SINGLE point for the copying sites (split, fragment, overlap, paste…): a new field added
    /// here is inherited everywhere, instead of being forgotten site by site.
    /// `plugins`/`instruments` stay explicit: depending on the site one needs clones
    /// (`copiedPlugins`/`copiedInstruments`) or the original list (an object keeping its id).
    /// `pianoRollOpen` / `automationOpen` are NOT inherited (a copy is born folded).
    /// `automation` is, on the other hand: a copy/duplication/paste keeps its curves, and since
    /// the points are RELATIVE to the object's start, an identical geometry leaves them right.
    /// justes.
    ///
    /// The sites that change the start or cut the object (split, a time selection fragment,
    /// overlap) pass their own curves through the `automation` parameter — already shifted or
    /// cut with the model's primitives (@see AutomationLane.shifted / .split). They still go
    /// through the plugin remapping below: it is precisely so that a cutting site does not have to
    /// redo it by hand that it goes through this parameter rather than writing
    /// `copy.automation = …` afterwards.
    ///
    /// PLUGIN PARAMETER curves need one more care: most copying sites pass CLONED plugins, whose
    /// id is necessarily new (the engine's `_pluginMap` key is `ObjectPlugin.id` — reusing the id
    /// would make every copy point at the same instance). A `ParamRef.plugin` inherited as it is
    /// would therefore name a plugin that is not in this copy. We remap it, pairing up the leaves
    /// of the two flattened lists in the same order; whatever does not pair up is DROPPED rather
    /// than left dangling (a curve with no carrier is worse than a missing curve).
    /// `fadeInCurve` / `fadeOutCurve`: the SHAPE of one edge, for the rare caller that is not
    /// copying an edge but OPENING one. A shape is inherited by default — it is part of what the
    /// object is — but a copy born of matter being DIVIDED has an edge the cut just made, and that
    /// edge inherits nothing (@see EditViewModel.freshCutCurve). Passing the shape here rather
    /// than writing it back afterwards keeps it travelling beside the LENGTH it belongs to.
    func derivedCopy(id: UUID = UUID(), startTime: Double, duration: Double, lane: Int,
                     fadeIn: Double, fadeOut: Double,
                     fadeInCurve: FadeCurve? = nil, fadeOutCurve: FadeCurve? = nil,
                     plugins: [ObjectPlugin], instruments: [ObjectPlugin] = [],
                     sends: [AuxSend]? = nil,
                     automation: [AutomationLane]? = nil,
                     markers: [Marker]? = nil,
                     comments: [TimelineComment] = [],
                     araSource: ARASource?? = nil,
                     kind: Kind) -> SoundObject {
        var remap = Self.pluginIDRemap(from: self.plugins,     to: plugins)
        remap.merge(Self.pluginIDRemap(from: self.instruments, to: instruments)) { a, _ in a }
        // The THIRD root (INC 3): the copy keeps its sends, and their plugins are COPIES under fresh
        // ids like the chain's. `sends` = the caller's copy (`copiedSends(of:)`, which re-reads the
        // live states); nil = a cold copy made here — never the by-value one, which would give two
        // objects the same plugin ids.
        let derivedSends = sends ?? SendChain.mapPluginIDs(in: self.sends) { _ in UUID() }
        remap.merge(SendChain.pluginIDRemap(from: self.sends, to: derivedSends)) { a, _ in a }
        let inherited = automation ?? self.automation
        // Markers travel exactly like the curves: inherited as they are unless the caller, which
        // has just cut or fragmented, hands over the half that belongs to this copy.
        let inheritedMarkers = markers ?? self.markers
        // The ARA source travels with the object, under a NEW plugin id: the right half of a cut, a
        // paste, a duplicate all get the same retouches and diverge afterwards. `araSource` lets a
        // caller that has just re-read the LIVE archive hand it over (@see copiedARASource).
        let inheritedARA: ARASource?
        if let given = araSource { inheritedARA = given } else { inheritedARA = self.araSource?.copiedForNewObject() }
        var derived = SoundObject(id: id, startTime: startTime, duration: duration, lane: lane,
                    volume: volume, pan: pan, fadeIn: fadeIn, fadeOut: fadeOut,
                    // The LENGTHS are the caller's business (it cuts, trims, fragments); the
                    // SHAPES are the object's identity and are inherited unless the caller, which
                    // has just OPENED an edge, says otherwise.
                    fadeInCurve:  fadeInCurve  ?? self.fadeInCurve,
                    fadeOutCurve: fadeOutCurve ?? self.fadeOutCurve,
                    isMuted: isMuted, stemID: stemID,
                    plugins: plugins, instruments: instruments,
                    label: label, colorIndex: colorIndex, colorHex: colorHex,
                    sends: derivedSends, baseBPM: baseBPM,
                    consolidateID: consolidateID,
                    automation: inherited.compactMap { lane in
                        guard let ref = Self.remapping(lane.param, with: remap) else { return nil }
                        return AutomationLane(param: ref, points: lane.points)
                    },
                    automationTouchOrder: automationTouchOrder.compactMap {
                        Self.remapping($0, with: remap)
                    },
                    isInfinite: isInfinite,
                    loopEnabled: loopEnabled,
                    loopRangeStart: loopRangeStart,
                    loopRangeEnd: loopRangeEnd,
                    markers: inheritedMarkers,
                    // NOT inherited: the notes of a group belong to a place in time, so a copy, a
                    // right half or a fragment gets exactly the ones its caller names (default none).
                    comments: comments,
                    channelMode: channelMode,
                    kind: kind)
        derived.araSource = inheritedARA
        derived.video = video
        if case .group = kind { derived.ownTempo = ownTempo }      // a caller that carries the content elsewhere carries this too
        if isGroup, case .group = kind { derived.groupType = isMIDIGroup ? .midi : groupType }
        derived.heldLength = heldLength
        derived.videoEffects = videoEffects
        derived.recordInput = recordInput
        derived.recordMidiInput = recordMidiInput
        derived.recordTakeMode = recordTakeMode
        // The expressions travel with the clip; a caller that cuts it gives each piece its own (@see MidiExpressions.split).
        if case .midiClip = kind { derived.midiExpressions = midiExpressions; derived.mpe = mpe; derived.tuningRole = tuningRole }
        // A copy that holds the SAME notes keeps looking through the same window (a paste, a duplicate); one
        // whose notes the caller has cut or rebuilt does not — it is a classic clip unless the caller says
        // otherwise (@see `EditViewModel.midiPiece`).
        if let ref = liveMidiSequence, case .midiClip(let notes, _) = kind, ref.matches(notes) {
            derived.midiSequence = ref
        }
        return derived
    }

    /// A chain's plugin leaves, the branches of parallel blocks flattened in series order.
    static func pluginLeaves(_ plugins: [ObjectPlugin]) -> [ObjectPlugin] {
        plugins.flatMap { p -> [ObjectPlugin] in
            if p.isContainer { return p.childSeries.flatMap { pluginLeaves($0) } }
            return [p]
        }
    }

    /// A table of old id → new id, by POSITIONAL pairing of the leaves. That is legitimate because
    /// cloning (`copiedPlugins` / `copiedInstruments`) preserves the structure: it only reshuffles
    /// the ids. A copy that keeps its plugins as they are yields the identity.
    static func pluginIDRemap(from old: [ObjectPlugin], to new: [ObjectPlugin]) -> [UUID: UUID] {
        let a = pluginLeaves(old), b = pluginLeaves(new)
        guard a.count == b.count else {
            // A copy made without its plugins keeps its gain stages (@see CopiedPluginsChoice.none), and their curves.
            let stages = old.filter(\.isGainStage)
            guard stages.count == b.count, b.allSatisfy(\.isGainStage) else { return [:] }   // else we invent nothing
            return Dictionary(uniqueKeysWithValues: zip(stages.map(\.id), b.map(\.id)))
        }
        return Dictionary(uniqueKeysWithValues: zip(a.map(\.id), b.map(\.id)))
    }

    /// The `ParamRef` transposed into the copy. nil = a lost target (a plugin with no counterpart in
    /// the new chain). A copy that keeps its plugins as they are gets the IDENTITY table, so it
    /// goes down the same path without changing anything.
    static func remapping(_ ref: ParamRef, with remap: [UUID: UUID]) -> ParamRef? {
        guard case .plugin(let key, let paramID) = ref else { return ref }
        guard let newKey = remap[key] else { return nil }
        return .plugin(pluginKey: newKey, paramID: paramID)
    }

    // MARK: Codable

    enum CodingKeys: String, CodingKey {
        case id, startTime, duration, lane, volume, pan, fadeIn, fadeOut
        case fadeInCurve, fadeOutCurve
        case isMuted, stemID, plugins, instruments, label, colorIndex, colorHex, sends, baseBPM, kind
        case chainInGainDb, chainOutGainDb, pianoRollOpen
        case isInfinite, automation, automationOpen, automationTouch, loopEnabled
        case loopRangeStart, loopRangeEnd, ownTempo, countedIn, heldLength, markers, comments, fileSize, channelMode, araSource, recordInput, recordTakeMode, recordMidiInput, zoneInstruments, midiSequence, midiExpressions, mpe, tuningRole, video, videoEffects, groupType
        // The Swift identifier is "consolidated" (@see plan_consolidate.md); the JSON key stays
        // "definitionID" — a data contract, not a name a reader sees, and every session on disk
        // already carries it under that key (cas E7: rename the code, never the key).
        case consolidateID = "definitionID"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(startTime, forKey: .startTime)
        try c.encode(duration,  forKey: .duration)
        try c.encode(lane,      forKey: .lane)
        try c.encode(volume,    forKey: .volume)
        try c.encode(pan,       forKey: .pan)
        try c.encode(fadeIn,    forKey: .fadeIn)
        try c.encode(fadeOut,   forKey: .fadeOut)
        // Written only when they say something: a straight fade is the overwhelming case, and a
        // session file gains nothing from carrying "linear" on every object. A family with a bend
        // of zero IS straight (@see FadeCurve.isStraight), so it is not written either.
        if !fadeInCurve.isStraight  { try c.encode(fadeInCurve,  forKey: .fadeInCurve) }
        if !fadeOutCurve.isStraight { try c.encode(fadeOutCurve, forKey: .fadeOutCurve) }
        try c.encode(isMuted,   forKey: .isMuted)
        try c.encodeIfPresent(stemID,     forKey: .stemID)
        try c.encode(plugins,   forKey: .plugins)
        // A GROUP's instruments are its recording zone's (the MIDI input's sound): another key, so that no
        // reader of the old key — "a MIDI clip's instrument" — ever mistakes a zone for a clip.
        if !instruments.isEmpty { try c.encode(instruments, forKey: isGroup ? .zoneInstruments : .instruments) }
        try c.encodeIfPresent(label,      forKey: .label)
        try c.encodeIfPresent(colorIndex, forKey: .colorIndex)
        // A readable "#RRGGBB" rather than a decimal integer: the file is meant to be read.
        if let colorHex { try c.encode(ObjectColorChoice.format(colorHex), forKey: .colorHex) }
        if !sends.isEmpty { try c.encode(sends, forKey: .sends) }
        try c.encodeIfPresent(baseBPM, forKey: .baseBPM)
        try c.encodeIfPresent(consolidateID, forKey: .consolidateID)
        if pianoRollOpen { try c.encode(true, forKey: .pianoRollOpen) }
        // 'No point = no automation': empty rows are not written.
        let curves = automation.filter { !$0.points.isEmpty }
        if !curves.isEmpty { try c.encode(curves, forKey: .automation) }
        if automationOpen { try c.encode(true, forKey: .automationOpen) }
        // The memory of touched parameters: only write what still names something, so that a project
        // does not drag dead targets along from session to session.
        let touched = automationTouchOrder.filter { resolvesAutomationTarget($0) }
        if !touched.isEmpty { try c.encode(touched, forKey: .automationTouch) }
        if isInfinite { try c.encode(true, forKey: .isInfinite) }
        if loopEnabled { try c.encode(true, forKey: .loopEnabled) }
        try c.encodeIfPresent(loopRangeStart, forKey: .loopRangeStart)
        try c.encodeIfPresent(loopRangeEnd,   forKey: .loopRangeEnd)
        if isGroup { try c.encodeIfPresent(ownTempo, forKey: .ownTempo) }
        if isGroup { try c.encode(isMIDIGroup ? .midi : groupType, forKey: .groupType) }
        try c.encodeIfPresent(countedIn, forKey: .countedIn)
        try c.encodeIfPresent(heldLength,     forKey: .heldLength)
        if !markers.isEmpty { try c.encode(markers, forKey: .markers) }
        if !comments.isEmpty { try c.encode(comments, forKey: .comments) }
        try c.encodeIfPresent(fileSize, forKey: .fileSize)
        // Written only when it says something: LR is the overwhelming case (a key absent = LR).
        if channelMode.isActive { try c.encode(channelMode, forKey: .channelMode) }
        try c.encodeIfPresent(araSource, forKey: .araSource)
        try c.encodeIfPresent(video, forKey: .video)
        if !videoEffects.isEmpty { try c.encode(videoEffects, forKey: .videoEffects) }
        try c.encodeIfPresent(recordInput, forKey: .recordInput)
        try c.encodeIfPresent(recordInput == nil ? recordMidiInput : nil, forKey: .recordMidiInput)
        try c.encodeIfPresent(recordTakeMode?.stored, forKey: .recordTakeMode)
        // Written only while it holds (a clip edited, or rebuilt by a site that does not know about
        // sequences, is a classic clip in the file — which is why no migration is needed).
        try c.encodeIfPresent(liveMidiSequence, forKey: .midiSequence)
        if isMIDI, !midiExpressions.isEmpty { try c.encode(midiExpressions, forKey: .midiExpressions) }
        if isMIDI, mpe { try c.encode(true, forKey: .mpe) }
        if isMIDI { try c.encodeIfPresent(tuningRole, forKey: .tuningRole) }
        try c.encode(kind, forKey: .kind)
    }

    init(from decoder: Decoder) throws {
        let c      = try decoder.container(keyedBy: CodingKeys.self)
        id         = try c.decode(UUID.self,   forKey: .id)
        startTime  = try c.decode(Double.self, forKey: .startTime)
        duration   = try c.decode(Double.self, forKey: .duration)
        lane       = try c.decode(Int.self,    forKey: .lane)
        volume     = try c.decode(Float.self,  forKey: .volume)
        pan        = try c.decode(Float.self,  forKey: .pan)
        fadeIn     = try c.decodeIfPresent(Double.self, forKey: .fadeIn)  ?? 0.0
        fadeOut    = try c.decodeIfPresent(Double.self, forKey: .fadeOut) ?? 0.0
        fadeInCurve  = try c.decodeIfPresent(FadeCurve.self, forKey: .fadeInCurve)  ?? .linear
        fadeOutCurve = try c.decodeIfPresent(FadeCurve.self, forKey: .fadeOutCurve) ?? .linear
        isMuted    = try c.decodeIfPresent(Bool.self,   forKey: .isMuted) ?? false
        stemID     = try c.decodeIfPresent(UUID.self,   forKey: .stemID)
        plugins    = try c.decodeIfPresent([ObjectPlugin].self, forKey: .plugins) ?? []
        instruments = try c.decodeIfPresent([ObjectPlugin].self, forKey: .instruments)
            ?? c.decodeIfPresent([ObjectPlugin].self, forKey: .zoneInstruments) ?? []
        label      = try c.decodeIfPresent(String.self, forKey: .label)
        colorIndex = try c.decodeIfPresent(Int.self,    forKey: .colorIndex)
        // "#RRGGBB" (what is written); a plain integer is tolerated, as is a text that does not parse
        // (a hand-edited file): the object then has no free colour rather than a failed load.
        if let text = try? c.decodeIfPresent(String.self, forKey: .colorHex) {
            colorHex = ObjectColorChoice.parse(text)
        } else if let n = try? c.decodeIfPresent(Int.self, forKey: .colorHex), (0...0xFFFFFF).contains(n) {
            colorHex = n
        } else {
            colorHex = nil
        }
        sends      = try c.decodeIfPresent([AuxSend].self, forKey: .sends) ?? []
        // Before format 57 a send taken IN the chain did not follow the fader; only its marker tells.
        struct Follows: Decodable { var followsMix: Bool? }
        if let read = try? c.decodeIfPresent([Follows].self, forKey: .sends), read.count == sends.count {
            for i in sends.indices where read[i].followsMix == nil
                && ObjectPlugin.sendMarkerChainIndex(auxID: sends[i].auxID, in: plugins) != nil { sends[i].followsMix = false }
        }
        baseBPM    = try c.decodeIfPresent(Double.self, forKey: .baseBPM)
        consolidateID = try c.decodeIfPresent(UUID.self, forKey: .consolidateID)
        legacyChainInGainDb  = try c.decodeIfPresent(Float.self, forKey: .chainInGainDb)  ?? 0
        legacyChainOutGainDb = try c.decodeIfPresent(Float.self, forKey: .chainOutGainDb) ?? 0
        pianoRollOpen  = try c.decodeIfPresent(Bool.self, forKey: .pianoRollOpen) ?? false
        automation     = try c.decodeIfPresent([AutomationLane].self, forKey: .automation) ?? []
        automationOpen = try c.decodeIfPresent(Bool.self, forKey: .automationOpen) ?? false
        automationTouchOrder = try c.decodeIfPresent([ParamRef].self, forKey: .automationTouch) ?? []
        isInfinite     = try c.decodeIfPresent(Bool.self, forKey: .isInfinite) ?? false
        loopEnabled    = try c.decodeIfPresent(Bool.self, forKey: .loopEnabled) ?? false
        loopRangeStart = try c.decodeIfPresent(Double.self, forKey: .loopRangeStart)
        loopRangeEnd   = try c.decodeIfPresent(Double.self, forKey: .loopRangeEnd)
        // A map this build cannot read reads as absent: the group follows the one above.
        ownTempo       = try? c.decodeIfPresent(TempoFrame.self, forKey: .ownTempo)
        countedIn      = try? c.decodeIfPresent(TempoFrame.self, forKey: .countedIn)
        heldLength     = try c.decodeIfPresent(HeldLength.self, forKey: .heldLength)
        // A region an older file gave to an object becomes the marker of its start (M-EXP-09).
        markers        = (try c.decodeIfPresent([Marker].self, forKey: .markers) ?? [])
            .map { var m = $0; m.duration = 0; return m }
        comments       = try c.decodeIfPresent([TimelineComment].self, forKey: .comments) ?? []
        fileSize       = try c.decodeIfPresent(Int64.self, forKey: .fileSize)
        // A value this build does not know (written by a later one) reads as LR rather than
        // failing the whole project: the choice is playback-only, the sound is still there.
        channelMode    = (try? c.decodeIfPresent(ChannelMode.self, forKey: .channelMode)) ?? .lr
        // A source this build cannot read (written by a later one) is dropped, not fatal: the object
        // then plays its file, dry. Absent in every session before format 20.
        araSource      = try? c.decodeIfPresent(ARASource.self, forKey: .araSource)
        // A picture facet this build cannot read reads as absent (the object then is an ordinary clip
        // of a file it cannot play: a ghost, never a crash).
        video          = try? c.decodeIfPresent(VideoFacet.self, forKey: .video)
        // Effects this build cannot read read as none (the picture is shown dry).
        videoEffects   = ((try? c.decodeIfPresent([VideoEffect].self, forKey: .videoEffects)) ?? nil) ?? []
        // An input reference this build cannot read reads as absent (the group is just not armable).
        recordInput    = try? c.decodeIfPresent(InputRef.self, forKey: .recordInput)
        // One source: when a file names both, the card input wins.
        recordMidiInput = recordInput == nil ? (try? c.decodeIfPresent(MidiInputRef.self, forKey: .recordMidiInput)) : nil
        // Absent (or a value this build does not know) = the default, `.mute`; stored as nil.
        recordTakeMode = (try? c.decodeIfPresent(RecordTakeMode.self, forKey: .recordTakeMode))?.stored
        kind       = try c.decode(Kind.self, forKey: .kind)
        // Absent (a file before format 62), or a type this build does not know: read from what the group holds.
        if isGroup {
            if let t = try? c.decodeIfPresent(GroupType.self, forKey: .groupType) { groupType = t } else { settleLegacyGroupType() }
        }
        settleInstrumentBranches()
        // The signature is not in the file: it is what the notes held here say, read now.
        if case .midiClip(let notes, _) = kind,
           let ref = try? c.decodeIfPresent(MidiSequenceRef.self, forKey: .midiSequence) {
            midiSequence = ref.signed(notes)
        }
        // Expressions this build cannot read read as none: the notes are still there.
        midiExpressions = ((try? c.decodeIfPresent([MidiExpressionLane].self, forKey: .midiExpressions)) ?? nil) ?? []
        mpe = try c.decodeIfPresent(Bool.self, forKey: .mpe) ?? false
        tuningRole = (try c.decodeIfPresent(String.self, forKey: .tuningRole)).flatMap(TuningRole.init)      // a later one is read as none
    }
}
