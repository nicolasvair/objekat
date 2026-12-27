import Foundation

// MARK: - Control mapping: the model (docs/plan_midi_mapping.md, 2.2 and 2.13)
//
// A MAPPING says « this source drives that target »: a controller's CC, a note, or a key of the
// computer keyboard on one side; an object's parameter, a bus plugin's parameter, a switch, or an
// action on the other. This file is the MODEL and nothing else — increment 1 of the mapping work.
// Listening to a device, routing, applying a value to a target, learning and the window all come
// later and read these types; none of them lives here.
//
// ═══ The rules the types carry ═══
//
//  - TARGETS ARE FIXED. An object is named by its UUID, a bus by its UUID, a plugin by its id: nothing
//    is resolved relative to anything. Copying an object mints a new UUID, so the copy has NO mapping;
//    that is the intended behaviour, not a gap.
//  - NOTHING ABOUT TIME OR ACTIVITY IS STORED. Whether a target is « active here » is a question put
//    to the project when a message arrives (increment 3), never an attribute of the mapping.
//  - THERE IS NO « BUTTON » SETTING. A mapping is treated as a button when its mode is not
//    `.continuous`, or its target is a switch or an action, or its source is a note or a key
//    (plan 2.6): derived, never stored. `allowsContinuous` / `defaultMode` below are the two halves of
//    that rule the model itself needs (what may be written, what a new mapping starts as).
//  - THE FILE IS WRITTEN WITH ITS DEFAULTS LEFT OUT (like `channelMode`): `mode` only when it is not
//    `continuous`, `takeover` only when it is not `scaled`, `invert`/`feedback` only when true,
//    `min`/`max` only when set. A reader treats an absent key as the default.
//  - EVERY DISCRIMINATED UNION is Codable by a `type` string (like `ParamRef` and `SoundObject.Kind`):
//    the JSON stays readable and a case added later renumbers nothing. An unknown `type` is a decoding
//    ERROR — except an unknown ACTION id, which is kept verbatim and inert (see `MappableAction`).
//
// Pure Foundation + `ParamRef`: the file compiles alone (tools/test_control_mapping_codable.swift).

// MARK: Sources

/// A MIDI device as the project remembers it: the engine's own id (`midiin_<hash>`), plus the name to
/// fall back on when the same controller shows up under another id (another port, another machine).
/// Matching ids to live devices is the listener's job (increment 2); the model only stores both.
struct MidiDeviceRef: Codable, Hashable {
    var id: String
    var name: String
}

/// The modifier keys held with a key, as a set. A OWN type rather than AppKit's flags: the model
/// stays free of AppKit, and the JSON spells them the way the command API does — `"cmd"`, `"ctrl"`,
/// `"alt"`, `"shift"` (an array, always in that alphabetical order, so a file never changes from one
/// save to the next).
struct KeyModifiers: OptionSet, Hashable, Codable {
    let rawValue: Int
    init(rawValue: Int) { self.rawValue = rawValue }

    static let command = KeyModifiers(rawValue: 1 << 0)
    static let shift   = KeyModifiers(rawValue: 1 << 1)
    static let option  = KeyModifiers(rawValue: 1 << 2)
    static let control = KeyModifiers(rawValue: 1 << 3)

    /// In the order they are written.
    private static let named: [(name: String, flag: KeyModifiers)] = [
        ("alt", .option), ("cmd", .command), ("ctrl", .control), ("shift", .shift),
    ]

    /// The names of the held modifiers, in the written order.
    var names: [String] { Self.named.filter { contains($0.flag) }.map(\.name) }

    /// nil when a name is not one of `alt`, `cmd`, `ctrl`, `shift`.
    init?(names: [String]) {
        var set = KeyModifiers()
        for n in names {
            guard let hit = Self.named.first(where: { $0.name == n }) else { return nil }
            set.insert(hit.flag)
        }
        self = set
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        var names: [String] = []
        while !c.isAtEnd { names.append(try c.decode(String.self)) }
        guard let set = KeyModifiers(names: names) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath,
                debugDescription: "unknown key modifier in \(names) (alt, cmd, ctrl, shift)"))
        }
        self = set
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.unkeyedContainer()
        for n in names { try c.encode(n) }
    }
}

/// A key of the computer keyboard as a source: the PHYSICAL key code and the modifiers held with it.
/// `display` (« ⌥F5 ») is what the learning captured for the list — cosmetic: two chords are the same
/// source when key code and modifiers agree, whatever their label says.
struct KeyChord: Hashable {
    var keyCode: UInt16
    var modifiers: KeyModifiers = []
    var display: String = ""

    static func == (a: KeyChord, b: KeyChord) -> Bool {
        a.keyCode == b.keyCode && a.modifiers == b.modifiers
    }
    func hash(into hasher: inout Hasher) {
        hasher.combine(keyCode)
        hasher.combine(modifiers)
    }
}

/// Where a control comes from. Increment 1: MIDI CC, MIDI note, computer key. Later increments add
/// osc / serial / script as new cases — Codable by `type`, nothing renumbered.
enum ControlSource: Codable, Hashable {
    /// `channel` is 1…16 (what a person reads on the controller), `number` 0…127.
    case midiCC(device: MidiDeviceRef, channel: Int, number: Int)
    case midiNote(device: MidiDeviceRef, channel: Int, note: Int)
    case key(KeyChord)
    /// An OSC address (« /1/fader1 »), whoever sends it (step 4): a continuous value 0…1 like a CC, a button when its target is one.
    case osc(address: String)

    private enum CodingKeys: String, CodingKey {
        case type, device, channel, number, note, keyCode, modifiers, display, address
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .midiCC(let device, let channel, let number):
            try c.encode("midiCC", forKey: .type)
            try c.encode(device, forKey: .device)
            try c.encode(channel, forKey: .channel)
            try c.encode(number, forKey: .number)
        case .midiNote(let device, let channel, let note):
            try c.encode("midiNote", forKey: .type)
            try c.encode(device, forKey: .device)
            try c.encode(channel, forKey: .channel)
            try c.encode(note, forKey: .note)
        case .key(let chord):
            try c.encode("key", forKey: .type)
            try c.encode(chord.keyCode, forKey: .keyCode)
            if !chord.modifiers.isEmpty { try c.encode(chord.modifiers, forKey: .modifiers) }
            if !chord.display.isEmpty { try c.encode(chord.display, forKey: .display) }
        case .osc(let address):
            try c.encode("osc", forKey: .type)
            try c.encode(address, forKey: .address)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "midiCC":
            self = .midiCC(device: try c.decode(MidiDeviceRef.self, forKey: .device),
                           channel: try c.decode(Int.self, forKey: .channel),
                           number: try c.decode(Int.self, forKey: .number))
        case "midiNote":
            self = .midiNote(device: try c.decode(MidiDeviceRef.self, forKey: .device),
                             channel: try c.decode(Int.self, forKey: .channel),
                             note: try c.decode(Int.self, forKey: .note))
        case "key":
            self = .key(KeyChord(keyCode: try c.decode(UInt16.self, forKey: .keyCode),
                                 modifiers: try c.decodeIfPresent(KeyModifiers.self, forKey: .modifiers) ?? [],
                                 display: try c.decodeIfPresent(String.self, forKey: .display) ?? ""))
        case "osc":
            self = .osc(address: try c.decode(String.self, forKey: .address))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c,
                debugDescription: "unknown ControlSource: \(other)")
        }
    }

    /// A note or a key: a thing that is pressed and released, never swept — a button by nature (2.6).
    var isNoteOrKey: Bool {
        switch self {
        case .midiNote, .key:  return true
        case .midiCC, .osc:    return false
        }
    }

    var isMIDI: Bool {
        switch self {
        case .midiCC, .midiNote: return true
        case .key, .osc:         return false
        }
    }

    var isKey: Bool { if case .key = self { return true }; return false }
    var isOSC: Bool { if case .osc = self { return true }; return false }
}

// MARK: Targets

/// A two-state parameter of an object that is NOT a `ParamRef` (it is not automatable).
enum SwitchKind: String, Codable, Hashable {
    case mute
    /// The object's own confirmed solo: a state of listening, never in the undo nor in the file.
    case solo
}

/// What a control drives. Fixed addressing (UUIDs), never relative.
enum ControlTarget: Codable, Hashable {
    /// A continuous parameter of an object: its volume, pan, a send's level, or a parameter of one of
    /// ITS plugins (`ParamRef.plugin`).
    case param(objectID: UUID, ref: ParamRef)
    /// A parameter of a plugin of a BUS — a stem, or the Main — gain stages included (a gain stage is a
    /// plugin like another). A bus is not a `SoundObject` and has no volume of its own to reach here:
    /// what a bus offers is its plugins. `stemID` is the bus's own UUID (the Main's too: it is the
    /// first stem, `EditViewModel.mainStemID`).
    case stemPlugin(stemID: UUID, pluginKey: UUID, paramID: String)
    /// A switch of an object (mute, solo).
    case objectSwitch(objectID: UUID, kind: SwitchKind)
    /// A transport or navigation action, by catalogue id.
    case action(MappableAction)

    private enum CodingKeys: String, CodingKey {
        case type, objectID, param, stemID, pluginKey, paramID, kind, action
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .param(let objectID, let ref):
            try c.encode("param", forKey: .type)
            try c.encode(objectID, forKey: .objectID)
            try c.encode(ref, forKey: .param)
        case .stemPlugin(let stemID, let pluginKey, let paramID):
            try c.encode("stemPlugin", forKey: .type)
            try c.encode(stemID, forKey: .stemID)
            try c.encode(pluginKey, forKey: .pluginKey)
            try c.encode(paramID, forKey: .paramID)
        case .objectSwitch(let objectID, let kind):
            try c.encode("objectSwitch", forKey: .type)
            try c.encode(objectID, forKey: .objectID)
            try c.encode(kind, forKey: .kind)
        case .action(let action):
            try c.encode("action", forKey: .type)
            try c.encode(action, forKey: .action)
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "param":
            self = .param(objectID: try c.decode(UUID.self, forKey: .objectID),
                          ref: try c.decode(ParamRef.self, forKey: .param))
        case "stemPlugin":
            self = .stemPlugin(stemID: try c.decode(UUID.self, forKey: .stemID),
                               pluginKey: try c.decode(UUID.self, forKey: .pluginKey),
                               paramID: try c.decode(String.self, forKey: .paramID))
        case "objectSwitch":
            self = .objectSwitch(objectID: try c.decode(UUID.self, forKey: .objectID),
                                 kind: try c.decode(SwitchKind.self, forKey: .kind))
        case "action":
            self = .action(try c.decode(MappableAction.self, forKey: .action))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c,
                debugDescription: "unknown ControlTarget: \(other)")
        }
    }

    /// The object this target is aimed at, if it is aimed at one (what a cut has to ask about, and what
    /// the activity index will resolve).
    var objectID: UUID? {
        switch self {
        case .param(let id, _), .objectSwitch(let id, _): return id
        case .stemPlugin, .action:                        return nil
        }
    }

    /// A continuous target: a value in a range, as opposed to a switch or an action.
    var isContinuous: Bool {
        switch self {
        case .param, .stemPlugin:      return !isStageMute
        case .objectSwitch, .action:   return false
        }
    }

    /// The parameter id of a gain stage's mute (`GainStageValues.muteParamID`, spelled here because this file compiles alone).
    static let stageMuteParamID = "mute"

    /// The mute of a GAIN STAGE (on an object, a send's mini-chain or a bus): a plugin parameter by its address, a switch by
    /// what it is — it answers a controller exactly as an object's own mute does. Told by the parameter's id alone, which
    /// belongs to nobody else: the engine's own plugins have no « mute », and an AU's or a VST's ids are its native numbers.
    /// Derived like the button rule, so the mappings a project already has follow it too.
    var isStageMute: Bool {
        switch self {
        case .param(_, .plugin(_, let paramID)), .stemPlugin(_, _, let paramID): return paramID == Self.stageMuteParamID
        default: return false
        }
    }
}

// MARK: Mapping

struct ControlMapping: Codable, Identifiable, Equatable {

    /// How the control's value is read.
    enum Mode: String, Codable, Equatable {
        /// The value follows the control (a knob, a fader). Only for a CC on a continuous target.
        case continuous
        /// Each press flips: a switch toggles, a continuous target alternates between `max` and `min`.
        case toggle
        /// Pressed = on (`max`), released = off (`min`).
        case momentary
    }

    /// What happens when the object under the head changes and the controller no longer matches the
    /// target's value (plan 2.5). Read ONLY by a continuous mapping.
    enum Takeover: String, Codable, Equatable {
        /// The target takes the controller's value at once.
        case jump
        /// Ableton's « Value Scaling »: the target catches up proportionally, meeting the controller at
        /// the ends of its travel. The default.
        case scaled
    }

    let id: UUID
    var source: ControlSource
    var target: ControlTarget
    var mode: Mode = .continuous
    var takeover: Takeover = .scaled
    var invert = false
    /// The ends of the target's travel, in the TARGET'S OWN UNITS (dB, −1…1, 0…1 for a plugin), so the
    /// file reads without a table. nil = the law's default (@see `ControlTargetLaw.defaultRange`).
    /// `minValue > maxValue` is allowed and is the same thing as `invert`.
    var minValue: Float? = nil
    var maxValue: Float? = nil
    /// « Send back to the controller » (its LED ring…). Stored from now on, acted on at the output
    /// step; the window greys it with that mention until then.
    var feedback = false

    init(id: UUID = UUID(), source: ControlSource, target: ControlTarget,
         mode: Mode = .continuous, takeover: Takeover = .scaled, invert: Bool = false,
         minValue: Float? = nil, maxValue: Float? = nil, feedback: Bool = false) {
        self.id = id; self.source = source; self.target = target
        self.mode = mode; self.takeover = takeover; self.invert = invert
        self.minValue = minValue; self.maxValue = maxValue; self.feedback = feedback
    }

    private enum CodingKeys: String, CodingKey {
        case id, source, target, mode, takeover, invert, feedback
        case minValue = "min", maxValue = "max"
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(source, forKey: .source)
        try c.encode(target, forKey: .target)
        if mode != .continuous { try c.encode(mode, forKey: .mode) }
        if takeover != .scaled { try c.encode(takeover, forKey: .takeover) }
        if invert { try c.encode(true, forKey: .invert) }
        if let minValue { try c.encode(minValue, forKey: .minValue) }
        if let maxValue { try c.encode(maxValue, forKey: .maxValue) }
        if feedback { try c.encode(true, forKey: .feedback) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        source = try c.decode(ControlSource.self, forKey: .source)
        target = try c.decode(ControlTarget.self, forKey: .target)
        mode = try c.decodeIfPresent(Mode.self, forKey: .mode) ?? .continuous
        takeover = try c.decodeIfPresent(Takeover.self, forKey: .takeover) ?? .scaled
        invert = try c.decodeIfPresent(Bool.self, forKey: .invert) ?? false
        minValue = try c.decodeIfPresent(Float.self, forKey: .minValue)
        maxValue = try c.decodeIfPresent(Float.self, forKey: .maxValue)
        feedback = try c.decodeIfPresent(Bool.self, forKey: .feedback) ?? false
    }

    // MARK: The button rule, as far as the model needs it (plan 2.6)

    /// Whether `continuous` is a mode this pair can have: only a CC sweeping a continuous target. A
    /// note or a key is pressed and released; a switch and an action have no range to sweep.
    static func allowsContinuous(source: ControlSource, target: ControlTarget) -> Bool {
        !source.isNoteOrKey && target.isContinuous
    }

    /// The mode a NEW mapping starts in: `continuous` where it can be, `toggle` otherwise (a note or a
    /// key on anything, a CC on a switch or an action — the Twister's push-button).
    static func defaultMode(source: ControlSource, target: ControlTarget) -> Mode {
        allowsContinuous(source: source, target: target) ? .continuous : .toggle
    }

    /// The mode as it is READ: a file (or a script) that says `continuous` for a pair that cannot be
    /// continuous is read as `toggle`.
    var effectiveMode: Mode {
        mode == .continuous && !Self.allowsContinuous(source: source, target: target) ? .toggle : mode
    }
}
