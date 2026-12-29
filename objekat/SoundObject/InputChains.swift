import Foundation

// MARK: - What an input carries: FX on a card input, an instrument on a MIDI input
//
// docs/plan_groupes_midi.md, 2.6 / E9. A chain belongs to the PROJECT (key `ProjectDocument.inputChains`, a sibling of
// `recordInputs`, which stays a Foundation-pure unit): it colours what is HEARD of the input — a recording is taken
// from the device, before any of it. Each chain has a `hostID`: the id the plugin pipeline addresses it by, exactly like
// a stem's (`plugin.*`, the synoptic, the editors). The id is stable as long as the chain exists.
//
//  - audio: FX, keyed by `InputRef.key` ("3", "1-2") like the names — a pair taken apart keeps its chain under "1-2";
//  - MIDI: ONE instrument, then audio FX played after it, keyed by the device id; the name travels with it so a device
//    that comes back under another id is found by `MidiInputResolver` (an absent one leaves the chain dormant).
//
// The input GROUPS live here too (E-MID-07), so that they are saved, undone and carried by a tab with the chains. The chains
// of a group sit in the same two dictionaries, which is all the plugin pipeline has to know: the group's own under
// "<group id>" (its host IS the group's id), its inputs' under "<group id>/<key>".
//
// An empty chain is not worth a key: it is not written (`isEmpty`). Every key is optional on reading.

struct InputChain: Codable, Equatable {
    var hostID: UUID
    var plugins: [ObjectPlugin]

    var isEmpty: Bool { plugins.isEmpty }
}

struct MidiInputChain: Codable, Equatable {
    var hostID: UUID
    var input: MidiInputRef
    var instrument: ObjectPlugin?
    /// Audio FX played AFTER the instrument (engine order: instrument, then these). Optional on reading: a chain written
    /// before they existed has only an instrument.
    var plugins: [ObjectPlugin] = []

    var isEmpty: Bool { instrument == nil && plugins.isEmpty }

    init(hostID: UUID, input: MidiInputRef, instrument: ObjectPlugin? = nil, plugins: [ObjectPlugin] = []) {
        self.hostID = hostID
        self.input = input
        self.instrument = instrument
        self.plugins = plugins
    }

    // By hand: with a synthesised `init(from:)` the missing `plugins` key of an already-saved chain would throw, and
    // `InputChains.Lenient` would drop the whole chain in silence.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hostID = try c.decode(UUID.self, forKey: .hostID)
        input = try c.decode(MidiInputRef.self, forKey: .input)
        instrument = try c.decodeIfPresent(ObjectPlugin.self, forKey: .instrument)
        plugins = (try? c.decodeIfPresent([ObjectPlugin].self, forKey: .plugins)) ?? []
    }

    // No `plugins` key when there are none: a chain without FX is written exactly as before.
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(hostID, forKey: .hostID)
        try c.encode(input, forKey: .input)
        try c.encodeIfPresent(instrument, forKey: .instrument)
        if !plugins.isEmpty { try c.encode(plugins, forKey: .plugins) }
    }

    enum CodingKeys: String, CodingKey { case hostID, input, instrument, plugins }
}

/// Several inputs taken together (I-MID-16). Independent of the list and of the other groups: its own names, pairs and
/// effects, copied when it was made (M-MID-22).
struct InputGroup: Codable, Equatable, Identifiable {
    let id: UUID
    var name: String
    /// In the order of the list; no input twice.
    var inputs: [RecordSource]
    /// Custom names of its card inputs, by `InputRef.key`.
    var names: [String: String] = [:]

    init(id: UUID = UUID(), name: String, inputs: [RecordSource], names: [String: String] = [:]) {
        self.id = id; self.name = name; self.names = names
        self.inputs = Self.withoutOverlaps(inputs)
    }

    var audioInputs: [InputRef] { inputs.compactMap { if case .audio(let r) = $0 { return r } else { return nil } } }

    /// The key of the chain of one of its inputs.
    func key(_ source: RecordSource) -> String { InputChains.key(source, group: id) }

    // MARK: Editing (each returns whether anything changed)

    /// Reads two of its neighbouring inputs as one stereo input, in the place of the first of the two.
    mutating func pair(_ first: Int) -> Bool {
        let two = [first, first + 1].map { RecordSource.audio(InputRef(first: $0, count: 1)) }
        guard two.allSatisfy(inputs.contains), let at = inputs.firstIndex(where: two.contains) else { return false }
        inputs[at] = .audio(InputRef(first: first, count: 2))
        inputs.removeAll(where: two.contains)
        return true
    }

    mutating func unpair(_ first: Int) -> Bool {
        guard let at = inputs.firstIndex(of: .audio(InputRef(first: first, count: 2))) else { return false }
        inputs.replaceSubrange(at...at, with: [first, first + 1].map { .audio(InputRef(first: $0, count: 1)) })
        return true
    }

    mutating func rename(_ ref: InputRef, to name: String?) -> Bool {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard names[ref.key] ?? "" != trimmed else { return false }
        names[ref.key] = trimmed.isEmpty ? nil : trimmed
        return true
    }

    /// Of two inputs that share a channel (or a MIDI input there twice), the first stays.
    private static func withoutOverlaps(_ inputs: [RecordSource]) -> [RecordSource] {
        var channels = Set<Int>(), devices = Set<String>()
        return inputs.filter {
            switch $0 {
            case .audio(let r):
                guard channels.isDisjoint(with: r.channels) else { return false }
                channels.formUnion(r.channels)
                return true
            case .midi(let m): return devices.insert(m.id).inserted
            }
        }
    }

    // MARK: The file: each input is {"input": …} or {"midi": …}

    private struct Item: Codable { var input: InputRef? = nil; var midi: MidiInputRef? = nil }
    enum CodingKeys: String, CodingKey { case id, name, inputs, names }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let items = try c.decode([Item].self, forKey: .inputs)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: (try? c.decodeIfPresent(String.self, forKey: .name)) ?? "",
                  inputs: items.compactMap { i in i.input.map { .audio($0) } ?? i.midi.map { .midi($0) } },
                  names: (try? c.decodeIfPresent([String: String].self, forKey: .names)) ?? [:])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(inputs.map { source -> Item in
            switch source {
            case .audio(let r): return Item(input: r)
            case .midi(let m): return Item(midi: m)
            }
        }, forKey: .inputs)
        if !names.isEmpty { try c.encode(names, forKey: .names) }
    }
}

struct InputChains: Codable, Equatable {
    /// In the order of the tab.
    var groups: [InputGroup] = []
    /// By `InputRef.key`.
    var audio: [String: InputChain] = [:]
    /// By the device id of `MidiInputChain.input`.
    var midi: [String: MidiInputChain] = [:]

    init(audio: [String: InputChain] = [:], midi: [String: MidiInputChain] = [:], groups: [InputGroup] = []) {
        self.groups = groups
        self.audio = audio
        self.midi = midi
    }

    /// Nothing worth writing.
    var isEmpty: Bool { groups.isEmpty && audio.values.allSatisfy(\.isEmpty) && midi.values.allSatisfy(\.isEmpty) }

    /// The same chains without the empty ones — what a file holds.
    var written: InputChains {
        InputChains(audio: audio.filter { !$0.value.isEmpty }, midi: midi.filter { !$0.value.isEmpty }, groups: groups)
    }

    // Every key optional, and a chain this build cannot read is dropped alone (a retouched file must not fail the project).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        audio = Self.lenient(try? c.decodeIfPresent([String: Lenient<InputChain>].self, forKey: .audio))
        midi = Self.lenient(try? c.decodeIfPresent([String: Lenient<MidiInputChain>].self, forKey: .midi))
        groups = ((try? c.decodeIfPresent([Lenient<InputGroup>].self, forKey: .groups)) ?? []).compactMap(\.value)
        // The chain of a group that is not there belongs to nobody.
        let known = Set(groups.map(\.id))
        audio = audio.filter { Self.group(ofKey: $0.key).map(known.contains) ?? true }
        midi = midi.filter { Self.group(ofKey: $0.key).map(known.contains) ?? true }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let w = written
        if !w.audio.isEmpty { try c.encode(w.audio, forKey: .audio) }
        if !w.midi.isEmpty { try c.encode(w.midi, forKey: .midi) }
        if !groups.isEmpty { try c.encode(groups, forKey: .groups) }
    }

    enum CodingKeys: String, CodingKey { case audio, midi, groups }

    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    private static func lenient<T>(_ raw: [String: Lenient<T>]?) -> [String: T] {
        (raw ?? [:]).compactMapValues(\.value)
    }

    // MARK: Lookup

    /// The key of the audio chain `hostID` names.
    func audioKey(ofHost hostID: UUID) -> String? {
        audio.first { $0.value.hostID == hostID }?.key
    }

    /// The device id of the MIDI chain `hostID` names.
    func midiKey(ofHost hostID: UUID) -> String? {
        midi.first { $0.value.hostID == hostID }?.key
    }

    func contains(host hostID: UUID) -> Bool {
        audioKey(ofHost: hostID) != nil || midiKey(ofHost: hostID) != nil
    }

    /// Every plugin the chains carry, flattened (the instruments included).
    var allPlugins: [ObjectPlugin] {
        func flat(_ plugins: [ObjectPlugin]) -> [ObjectPlugin] {
            plugins.flatMap { p -> [ObjectPlugin] in p.isContainer ? p.childSeries.flatMap { $0 } : [p] }
        }
        return audio.values.flatMap { flat($0.plugins) }
            + midi.values.flatMap { chain in (chain.instrument.map { [$0] } ?? []) + flat(chain.plugins) }
    }

    // MARK: Keys

    /// The key of an input's chain: alone in the list, after its group's id in a group.
    static func key(_ source: RecordSource, group: UUID? = nil) -> String {
        let own: String
        switch source {
        case .audio(let r): own = r.key
        case .midi(let m): own = m.id
        }
        return group.map { "\($0.uuidString)/\(own)" } ?? own
    }

    /// The group a key belongs to: nil for an input of the list.
    static func group(ofKey key: String) -> UUID? { UUID(uuidString: String(key.prefix(36))) }

    /// The input group `id` names.
    func group(_ id: UUID) -> InputGroup? { groups.first { $0.id == id } }

    /// Takes a group away, with every chain it holds.
    mutating func removeGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        audio = audio.filter { Self.group(ofKey: $0.key) != id }
        midi = midi.filter { Self.group(ofKey: $0.key) != id }
    }

    /// The `InputRef` a key stands for: "3" is mono on channel 3 (first 2), "1-2" the pair (first 0), in a group or not;
    /// nil for a group's own chain.
    static func inputRef(forKey key: String) -> InputRef? {
        let parts = (group(ofKey: key) == nil ? key[...] : key.dropFirst(37)).split(separator: "-").map(String.init)
        if parts.count == 1, let n = Int(parts[0]), n >= 1 { return InputRef(first: n - 1, count: 1) }
        if parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), a >= 1, b == a + 1 {
            return InputRef(first: a - 1, count: 2)
        }
        return nil
    }
}
