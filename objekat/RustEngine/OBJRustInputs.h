//
//  OBJRustInputs.h
//  objekat
//
//  What comes IN, for the Rust engine: the inputs of the card, listening to them, the chains laid on them, a group's
//  monitoring, the MIDI inputs, a recording. Included INSIDE the @implementation of OBJRustEngine.mm, and only there.
//  Main thread, except -midiFrom: (whatever thread delivers a message).
//
//  Listening is ONE set, stated whole: -syncListening says what should be heard, the session finds the difference by
//  itself (session.h, `settle`). A listening names its node; a node that is not in the project yet waits.
//

// MARK: The inputs of the card

- (std::vector<objinput::Device>)inputLayout {
    auto* dev = [self audioInputsOpen] ? _cards->getCurrentAudioDevice() : nullptr; if (!dev) return {};
    const int n = objInputWindowCount(*dev); const auto active = dev->getActiveInputChannels();
    std::vector<bool> open; for (int i = 0; i < n; ++i) open.push_back(active[i]);
    return objinput::describe(n, open, _inputPairs);
}
/// Whether the card has these channels open: a pair does not have to be one of the list (an input group has its own).
- (BOOL)isLiveInputFirst:(NSInteger)first count:(NSInteger)count {
    int open = 0; for (auto& d : [self inputLayout]) open += d.enabled && d.count == 1 && d.first >= first && d.first < first + count;
    return count > 0 && open == count;
}
- (NSArray<NSDictionary<NSString*, id>*>*)audioInputDevices {
    NSMutableArray* out = [NSMutableArray array]; auto* dev = _cards->getCurrentAudioDevice(); if (!dev) return out;
    const auto names = dev->getInputChannelNames();
    for (auto& d : [self inputLayout]) [out addObject:@{ @"name": rustNS(d.count == 2 ? names[d.first] + " + " + names[d.first + 1] : names[d.first]), @"first": @(d.first), @"count": @(d.count), @"enabled": @(d.enabled) }];
    return out;
}
- (void)setAudioInputStereoPairs:(NSArray<NSNumber*>*)firstChannels {
    _inputPairs.clear(); for (NSNumber* n in firstChannels) _inputPairs.push_back(n.intValue);
    [self syncInputMonitors];
}
- (NSArray<NSNumber*>*)audioInputStereoPairs {
    NSMutableArray* out = [NSMutableArray array]; auto* dev = _cards->getCurrentAudioDevice();
    for (int first : objinput::validPairs(dev ? objInputWindowCount(*dev) : 0, _inputPairs)) [out addObject:@(first)];
    return out;
}

// MARK: Listening

/// After every change of the card, of the pairs, or of what is wanted. It first forgets what no longer exists.
- (void)syncInputMonitors {
    auto gone = [&](const std::pair<int, int>& k) { return ![self isLiveInputFirst:k.first count:k.second]; };
    std::erase_if(_monitoredInputs, gone); std::erase_if(_armedInputs, gone);
    std::erase_if(_inputMonitorGains, [&](auto& k) { return gone(k.first); });
    [self syncListening];
}
- (void)syncListening {
    std::vector<oprust::Listen> want; std::map<std::pair<std::string, std::string>, std::shared_ptr<oprust::KeyDoor>> doors;
    const auto& last = _player->last;
    auto there = [&](const std::string& host) { return last && last->find(juce::String(host)) >= 0; };
    auto door = [&](const std::string& device, const std::string& node) {
        auto& d = doors[{ device, node }]; if (auto it = _doors.find({ device, node }); it != _doors.end()) d = it->second;
        if (!d) { d = std::make_shared<oprust::KeyDoor>(); d->id = _doorIDs++; }
        return d;
    };
    auto add = [&](const std::string& node, int first, int count, std::shared_ptr<oprust::KeyDoor> d, float db, bool group) {
        oprust::Listen l; l.name = juce::String::fromUTF8(node.c_str()); l.first = first; l.count = count; l.door = std::move(d); l.db = db; l.group = group; want.push_back(std::move(l));
    };
    // A card input: through its chain when it has one (its level is then the chain's, after its FX), else straight to the Main.
    for (auto& key : _monitoredInputs) {
        std::string host; for (auto& [id, h] : _hosts) if ([self isListHost:id] && h.device.empty() && h.input == key && there(id)) host = id;
        add(host.empty() ? "*main" : host, key.first, key.second, nullptr, host.empty() ? _inputMonitorGains[key] : 0.0f, false);
    }
    for (auto& [id, h] : _hosts) if ([self isListHost:id] && !h.device.empty() && _monitoredMidi.count(h.device) && _midi.count(h.device) && [self hostHasInstrument:id] && there(id)) add(id, 0, 0, door(h.device, id), 0, false);
    // An input of an input group: its chain, then the group's, which is where its node hangs. Its level is the node's.
    for (auto& [id, g] : _groupInputs) {
        auto it = _hosts.find(id); if (!g.heard || it == _hosts.end() || !there(id) || !there(g.group)) continue;
        const auto& h = it->second;
        if (h.device.empty()) { if ([self isLiveInputFirst:h.input.first count:h.input.second]) add(id, h.input.first, h.input.second, nullptr, 0, false); }
        else if (_midi.count(h.device) && [self hostHasInstrument:id]) add(id, 0, 0, door(h.device, id), 0, false);
    }
    // A group's own input goes in front of its chain, and is heard while the head is inside it: its window does that by itself.
    for (auto& [id, s] : _groupMonitors) {
        if (!s.midiDevice.empty()) { if (_midi.count(s.midiDevice)) add(id, 0, 0, door(s.midiDevice, id), 0, true); }
        else if ([self isLiveInputFirst:s.audio.first count:s.audio.second]) add(id, s.audio.first, s.audio.second, nullptr, 0, true);
    }
    { std::lock_guard<std::mutex> g(_midiLock); _doors.swap(doors); }
    [self keepListeningNear:want];
    _player->listen(std::move(want));
}
- (NSString* _Nullable)setAudioInputMonitor:(BOOL)on first:(NSInteger)first count:(NSInteger)count {
    if (on && ![self audioInputsOpen]) return @"the inputs are closed";
    if (on && ![self isLiveInputFirst:first count:count]) return @"no such input";
    if (on) _monitoredInputs.insert({ (int) first, (int) count }); else _monitoredInputs.erase({ (int) first, (int) count });
    [self syncInputMonitors];
    return nil;
}
- (NSString* _Nullable)setAudioInputMonitorGain:(float)db first:(NSInteger)first count:(NSInteger)count {
    if (![self audioInputsOpen]) return @"the inputs are closed";
    if (![self isLiveInputFirst:first count:count]) return @"no such input";
    _inputMonitorGains[{ (int) first, (int) count }] = db;
    for (auto& [id, h] : _hosts) if ([self isListHost:id] && h.input == std::pair<int, int>((int) first, (int) count)) [self needDocument];
    [self syncInputMonitors];
    return nil;
}
- (float)audioInputMonitorGainFirst:(NSInteger)first count:(NSInteger)count { auto it = _inputMonitorGains.find({ (int) first, (int) count }); return it == _inputMonitorGains.end() ? 0.0f : it->second; }
- (NSArray<NSDictionary<NSString*, NSNumber*>*>*)audioInputMonitors {
    NSMutableArray* out = [NSMutableArray array]; for (auto& k : _monitoredInputs) [out addObject:@{ @"first": @(k.first), @"count": @(k.second) }]; return out;
}

- (void)setMonitoredGroups:(NSArray<NSDictionary<NSString*, id>*>*)groups {
    _groupMonitors.clear();
    for (NSDictionary* d in groups) {
        NSString* group = d[@"group"]; NSString* device = d[@"device"]; if (group.length == 0) continue;
        auto& s = _groupMonitors[group.UTF8String]; if (device.length > 0) s.midiDevice = device.UTF8String; else s.audio = { [d[@"first"] intValue], [d[@"count"] intValue] };
    }
    [self syncListening];
}
- (NSArray<NSString*>*)monitoredGroupsLive {
    NSMutableArray* out = [NSMutableArray array]; if (!_player->last) return out;
    auto& plan = _player->last->plan;
    for (auto& [id, s] : _groupMonitors) {
        const int k = _player->last->find(juce::String(id)); if (k < 0) continue; const auto& n = plan.nodes[(size_t) k];
        if (n.kind != OP_GROUP || n.loop_out > n.loop_in || n.duration >= 1e5) continue;       // a looping group, an infinite one: none
        if (s.midiDevice.empty() ? [self isLiveInputFirst:s.audio.first count:s.audio.second] : (BOOL) (_midi.count(s.midiDevice) > 0)) [out addObject:rustNS(juce::String(id))];
    }
    return out;
}

/// In what plays now; "*main" = the Main. -1: not there.
- (int)nodeNamed:(const juce::String&)name {
    const auto& last = _player->last; if (!last) return -1; if (name != "*main") return last->find(name);
    for (size_t i = 0; i < last->plan.nodes.size(); ++i) if (last->plan.nodes[i].kind == OP_MASTER) return (int) i;
    return -1;
}
- (NSNumber*)pathLatencyOfStem:(NSString*)stem {
    const int node = [self nodeNamed:stem ? "stem " + rustJ(stem) : juce::String("*main")];
    return node < 0 ? nil : @(oprust::Session::reach(*_player->last, node).samples);
}

/// What an input takes to be heard (I-AUD-13): the card both ways, the latency chosen, the plugins crossed. The same sum the
/// engine works from (`Session::reach`), whether it is being heard or not.
- (NSDictionary<NSString*, id>*)delayTo:(const juce::String&)name keys:(BOOL)keys {
    auto* dev = _cards->getCurrentAudioDevice(); if (!dev || !dev->isOpen()) return nil;
    const auto& last = _player->last; const int node = [self nodeNamed:name];
    const auto r = last ? oprust::Session::reach(*last, node) : oprust::Session::Reach();
    const int in = dev->getInputLatencyInSamples(); if (!keys && in <= 0) return nil;       // the inputs are closed
    const int card = dev->getOutputLatencyInSamples() + (keys ? _player->H : in), total = card + (int) _player->card.D + r.samples;
    NSMutableDictionary* d = [NSMutableDictionary dictionaryWithDictionary:@{ @"samples": @(total), @"ms": @(1000.0 * total / _player->sr), @"card": @(card), @"chosen": @(_player->card.D), @"plugins": @(r.samples) }];
    if (r.plugin && r.plugin->p) { d[@"worst"] = @(r.worst); d[@"worstName"] = rustNS(r.plugin->p->getName()); d[@"worstMs"] = @(1000.0 * r.worst / _player->sr); }
    return d;
}
- (NSDictionary<NSString*, id>*)monitorDelayFirst:(NSInteger)first count:(NSInteger)count {
    juce::String to("*main"); for (auto& [id, h] : _hosts) if ([self isListHost:id] && h.device.empty() && h.input == std::pair<int, int>((int) first, (int) count) && _player->last && _player->last->find(juce::String(id)) >= 0) to = juce::String(id);
    return [self delayTo:to keys:NO];
}
- (NSDictionary<NSString*, id>*)monitorDelayOfMidiInput:(NSString*)deviceID {
    for (auto& [id, h] : _hosts) if ([self isListHost:id] && h.device == std::string(deviceID.UTF8String ?: "")) return [self delayTo:juce::String(id) keys:YES];
    return nil;
}
- (NSDictionary<NSString*, id>*)monitorDelayOfGroup:(NSString*)group midi:(BOOL)midi { return _player->last && _player->last->find(rustJ(group)) >= 0 ? [self delayTo:rustJ(group) keys:midi] : nil; }

- (NSDictionary<NSString*, id>*)monitorDelayOfInputHost:(NSString*)host midi:(BOOL)midi { return [self delayTo:_player->last && _player->last->find(rustJ(host)) >= 0 ? rustJ(host) : juce::String("*main") keys:midi]; }

// MARK: The input groups: an input's node hangs under its group's, the group's goes to the Main

/// The input groups themselves carry no input and are in no list; an input of a group is not the list's of the same channel.
- (BOOL)isListHost:(const std::string&)host { return !_groupInputs.count(host) && !_inputGroups.count(host); }
- (void)setInputGroups:(NSArray<NSDictionary<NSString*, id>*>*)groups {
    decltype(_groupInputs) inputs; decltype(_inputGroups) levels;
    for (NSDictionary* g in groups) {
        NSString* group = g[@"host"]; if (group.length == 0) continue; levels[group.UTF8String] = [g[@"db"] floatValue];
        for (NSDictionary* i in g[@"inputs"]) if (NSString* host = i[@"host"]; host.length > 0) inputs[host.UTF8String] = { group.UTF8String, [i[@"db"] floatValue], (bool) [i[@"heard"] boolValue] };
    }
    if (inputs == _groupInputs && levels == _inputGroups) return;
    _groupInputs.swap(inputs); _inputGroups.swap(levels); [self needDocument]; [self syncListening];
}
- (void)registerInputGroupHost:(NSString*)hostID { if (hostID.length == 0) return; _hosts[hostID.UTF8String]; [self needDocument]; [self syncListening]; }

// MARK: The chains of the inputs: a node of the project's graph with no window, straight to the Main (host.cpp, `inputHosts`)

- (BOOL)hostHasInstrument:(const std::string&)host { for (auto& k : _rack->keysOf(juce::String(host))) if (auto h = _rack->find(k); h && h->instrument) return YES; return NO; }
- (BOOL)registerAudioInputHost:(NSString*)hostID first:(NSInteger)first count:(NSInteger)count {
    if (hostID.length == 0) return NO;
    const std::pair<int, int> key { (int) first, (int) count };
    if (auto it = _hosts.find(hostID.UTF8String); it != _hosts.end() && it->second.input != key) [self unregisterInputHost:hostID];
    _hosts[hostID.UTF8String].input = key; [self needDocument]; [self syncInputMonitors];
    return [self inputHostIsLive:hostID];
}
- (BOOL)registerMidiInputHost:(NSString*)hostID device:(NSString*)device {
    if (hostID.length == 0 || device.length == 0) return NO;
    if (auto it = _hosts.find(hostID.UTF8String); it != _hosts.end() && it->second.device != device.UTF8String) [self unregisterInputHost:hostID];
    _hosts[hostID.UTF8String].device = device.UTF8String; [self needDocument]; [self syncListening];
    return YES;
}
- (void)unregisterInputHost:(NSString*)hostID {
    if (hostID.length == 0 || !_hosts.erase(hostID.UTF8String)) return;
    [self parkAllOf:hostID]; [self needDocument]; [self syncListening];
}
- (BOOL)inputHostIsLive:(NSString*)hostID {
    auto it = hostID.length ? _hosts.find(hostID.UTF8String) : _hosts.end(); if (it == _hosts.end()) return NO;
    return !it->second.device.empty() || _inputGroups.count(it->first) || [self isLiveInputFirst:it->second.input.first count:it->second.input.second];
}
/// Something was mounted on a host: heard through the graph, so by the next document. A chain the document does not carry
/// (`debug.input_host`) is kept here.
- (void)host:(NSString*)hostID mounted:(NSArray<NSDictionary*>*)list instrument:(BOOL)instrument {
    auto it = _hosts.find(hostID.UTF8String); if (it == _hosts.end()) return;
    juce::Array<juce::var> out;
    for (NSDictionary* e in list) if (NSString* key = e[@"id"] ?: e[@"pluginKey"]) {
        auto* o = new juce::DynamicObject(); o->setProperty("id", rustJ(key)); o->setProperty("identifier", rustJ(e[@"identifier"])); o->setProperty("formatName", rustJ(e[@"format"])); o->setProperty("name", rustJ(e[@"name"])); o->setProperty("isEnabled", true); out.add(juce::var(o));
    }
    (instrument ? it->second.instruments : it->second.plugins) = juce::var(out);
    [self needDocument]; [self syncListening];
}
- (void)layInputHosts:(const juce::var&)doc {
    auto* d = doc.getDynamicObject(); if (!d) return;
    juce::Array<juce::var> out; auto one = [](const juce::var& v) { juce::Array<juce::var> a; if (v.isObject()) a.add(v); return juce::var(a); };
    // The groups first: an input names the node it hangs under.
    for (bool groups : { true, false }) for (auto& [id, h] : _hosts) {
        const auto level = _inputGroups.find(id); const auto in = _groupInputs.find(id); if (groups != (level != _inputGroups.end())) continue;
        auto* o = new juce::DynamicObject(); juce::var chain;
        if (auto* all = doc["inputChains"][h.device.empty() ? "audio" : "midi"].getDynamicObject()) for (auto& p : all->getProperties()) if (p.value["hostID"].toString() == juce::String(id)) chain = p.value;
        o->setProperty("id", juce::String(id)); o->setProperty("plugins", chain.isObject() ? chain["plugins"] : h.plugins);
        if (!h.device.empty()) o->setProperty("instruments", chain.isObject() ? one(chain["instrument"]) : h.instruments);
        if (in != _groupInputs.end()) o->setProperty("parent", juce::String(in->second.group));
        const float db = groups ? level->second : in != _groupInputs.end() ? in->second.db : h.device.empty() ? (_inputMonitorGains.count(h.input) ? _inputMonitorGains[h.input] : 0.0f) : (_midiGains.count(h.device) ? _midiGains[h.device] : 0.0f);
        o->setProperty("gainDb", db); out.add(juce::var(o));
    }
    d->setProperty("inputHosts", juce::var(out));
}

// MARK: MIDI inputs

/// Any thread. The gate first (a message a mapping owns is nobody else's), then the device, then the « All MIDI Ins » mirror.
- (void)midiFrom:(OBJRustMidiInput*)in message:(const juce::MidiMessage&)m mirror:(BOOL)mirror {
    const uint64_t t = mach_absolute_time();
    if (_controlFilter->consume(in->id, in->name, m) || m.getRawDataSize() > 3) return;
    std::shared_ptr<Player> p; { std::lock_guard<std::mutex> g(_playerLock); p = _player; }
    std::shared_ptr<OBJRustMidiInput> all;
    { std::lock_guard<std::mutex> g(_midiLock); if (mirror) all = _allMidi; [self deliver:m from:*in at:p->x.clockAt(t) early:p->x.keyShift]; }
    if (all) { _controlFilter->consume(all->id, all->name, m); std::lock_guard<std::mutex> g(_midiLock); [self deliver:m from:*all at:p->x.clockAt(t) early:p->x.keyShift]; }
}
/// `_midiLock` held. `clock`: the card's; `early`: how far ahead of it the live path is computed.
- (void)deliver:(const juce::MidiMessage&)m from:(OBJRustMidiInput&)in at:(int64_t)clock early:(int64_t)early {
    const auto* b = m.getRawData(); const int n = m.getRawDataSize(); if (n < 1 || b[0] < 0x80 || b[0] >= 0xf0) return;
    if (m.isNoteOn()) in.activity.noteOn(m.getNoteNumber(), m.getVelocity()); else if (m.isNoteOff()) in.activity.noteOff(m.getNoteNumber(), 0);
    const uint8_t x = n > 1 ? b[1] : 0, y = n > 2 ? b[2] : 0; const std::string id = in.id.toStdString();
    for (auto& [k, d] : _doors) if (k.first == id && d->open.load()) op_midi_in_push(d->q, clock - early, b[0], x, y);
    if ((b[0] & 0xf0) == 0xb0 && n > 2) in.hear(b);
    if (_midiTaking) _midiTaken.push_back({ id, clock, { b[0], x, y } });
}
- (NSArray<NSDictionary<NSString*, id>*>*)midiInputDevices {
    NSMutableArray* out = [NSMutableArray array];
    for (auto& d : _midiList) [out addObject:@{ @"id": rustNS(d->id), @"identifier": rustNS(d->id), @"name": rustNS(d->name), @"virtual": @(d->isVirtual), @"computerKeyboard": @((BOOL) (d->name == kOBJComputerKeyboardMidiName)), @"enabled": @YES }];
    return out;
}
/// The list of the system, read again: the devices that stay keep their object, so what listens to them goes on. Never
/// during a recording.
- (void)scanMidi {
    if (_recordingActive) { _midiScanLate = YES; return; }
    _midiScanLate = NO; __unsafe_unretained OBJEngineCore* me = self;
    auto keep = [&](const juce::String& id, const juce::String& name, bool isVirtual, const juce::String& port) {
        if (auto it = _midi.find(id.toStdString()); it != _midi.end()) return it->second;
        auto d = std::make_shared<OBJRustMidiInput>(); d->id = id; d->name = name; d->isVirtual = isVirtual;
        d->got = [me](OBJRustMidiInput* in, const juce::MidiMessage& m) { [me midiFrom:in message:m mirror:YES]; };
        if (port.isNotEmpty()) { d->port = juce::MidiInput::openDevice(port, d.get()); if (d->port) d->port->start(); }
        return d;
    };
    std::vector<std::shared_ptr<OBJRustMidiInput>> list;
    list.push_back(keep("all_midi_in", "All MIDI Ins", true, {}));
    std::vector<juce::String> names { kOBJComputerKeyboardMidiName }; if ([OBJEngineCore isVirtualMidi]) names.push_back("OBJ Virtual MIDI");
    for (auto& n : names) list.push_back(keep("vmidiin_" + juce::String::toHexString(n.hashCode()), n, true, {}));
    auto ports = juce::MidiInput::getAvailableDevices(); std::sort(ports.begin(), ports.end(), [](auto& a, auto& b) { return a.identifier < b.identifier; });
    for (auto& p : ports) list.push_back(keep("midiin_" + juce::String::toHexString(p.identifier.hashCode()), p.name, false, p.identifier));
    std::map<std::string, std::shared_ptr<OBJRustMidiInput>> now; for (auto& d : list) now[d->id.toStdString()] = d;
    const bool same = list == _midiList; std::vector<std::shared_ptr<OBJRustMidiInput>> gone;
    for (auto& [k, d] : _midi) if (!now.count(k)) gone.push_back(d);
    { std::lock_guard<std::mutex> g(_midiLock); _midi.swap(now); _allMidi = list.front(); }
    _midiList = list; _midiActivity.clear(); for (auto& d : list) _midiActivity[d->id.toStdString()] = &d->activity;
    for (auto& d : gone) d->port.reset();                                       // outside the lock: closing waits for its thread
    if (same) return;
    [self syncListening];
    if (_onMidiDevicesChanged) _onMidiDevicesChanged();
}
- (NSString* _Nullable)setMidiInputMonitor:(BOOL)on device:(NSString*)device {
    if (device.length == 0) return @"no such MIDI input";
    const std::string d = device.UTF8String;
    if (on) {
        if (!_midi.count(d)) return @"no such MIDI input";
        bool has = false; for (auto& [id, h] : _hosts) has |= [self isListHost:id] && h.device == d && [self hostHasInstrument:id];
        if (!has) return @"this MIDI input has no instrument";
        _monitoredMidi.insert(d);
    } else _monitoredMidi.erase(d);
    [self syncListening];
    return nil;
}
- (NSArray<NSString*>*)midiInputMonitors { NSMutableArray* out = [NSMutableArray array]; for (auto& d : _monitoredMidi) [out addObject:rustNS(juce::String(d))]; return out; }
- (NSString* _Nullable)setMidiInputMonitorGain:(float)db device:(NSString*)device {
    if (device.length == 0 || !_midi.count(device.UTF8String)) return @"no such MIDI input";
    _midiGains[device.UTF8String] = db; [self needDocument]; return nil;
}
- (float)midiInputMonitorGainDevice:(NSString*)device { auto it = _midiGains.find(device.UTF8String ?: ""); return it == _midiGains.end() ? 0.0f : it->second; }

#include "../OBJMidiShared.h"

- (BOOL)hasMidiClipForID:(NSString*)uuid { return _player->last && _player->last->find(rustJ(uuid) + "/midi") >= 0; }
- (BOOL)isMidiClipMutedForID:(NSString*)uuid {
    if (!_player->last) return NO;
    const int k = _player->last->find(rustJ(uuid) + "/midi"); return k >= 0 && _player->last->plan.nodes[(size_t) k].muted == 1;
}

/// The zones a recording may take: captured only, a group's own monitoring is what makes them heard.
- (void)setMidiZones:(NSArray<NSDictionary<NSString*, id>*>*)zones {
    if (_recordingActive) return;
    _zones.clear(); for (NSDictionary* d in zones) if (NSString* z = d[@"zone"], *dev = d[@"device"]; z.length > 0 && dev.length > 0) _zones[z.UTF8String] = dev.UTF8String;
}
- (NSArray<NSString*>*)midiZonesLive { NSMutableArray* out = [NSMutableArray array]; for (auto& [z, d] : _zones) if (_midi.count(d)) [out addObject:rustNS(juce::String(z))]; return out; }

- (NSDictionary<NSString*, id>*)virtualMidiStatus {
    if (![OBJEngineCore isVirtualMidi]) return @{ @"active": @NO };
    NSString* id = @""; for (auto& d : _midiList) if (d->name == "OBJ Virtual MIDI") id = rustNS(d->id);
    return @{ @"active": @YES, @"device_id": id, @"name": @"OBJ Virtual MIDI", @"sent": @(_virtualSent.load()), @"pending": @(_virtualPending.load()) };
}
- (NSString*)sendVirtualMidiEvents:(NSArray<NSDictionary<NSString*, id>*>*)events device:(NSString*)device {
    if (![OBJEngineCore isVirtualMidi]) return @"the virtual MIDI input is not active (launch with --virtual-midi)";
    std::shared_ptr<OBJRustMidiInput> target; for (auto& d : _midiList) if (device.length > 0 ? d->id == rustJ(device) : d->name == "OBJ Virtual MIDI") target = d;
    if (!target) return @"no such MIDI input";
    struct Ev { double ms; juce::MidiMessage m; int click; }; std::vector<Ev> plan;
    for (NSDictionary* e in events) {
        NSString* k = e[@"kind"]; const bool bend = [k isEqual:@"bend"];
        if (![@[ @"on", @"off", @"cc", @"bend", @"pressure", @"poly" ] containsObject:k ?: @""]) return @"unknown kind of event";
        const int note = [e[@"note"] intValue], vel = e[@"velocity"] ? [e[@"velocity"] intValue] : 100, ch = e[@"channel"] ? [e[@"channel"] intValue] : 1;
        if (note < 0 || note > 127 || vel < 0 || vel > (bend ? 16383 : 127) || ch < 1 || ch > 16) return @"note, velocity or channel out of range";
        using M = juce::MidiMessage;
        plan.push_back({ std::max(0.0, [e[@"delay_ms"] doubleValue]), bend ? M::pitchWheel(ch, vel) : [k isEqual:@"pressure"] ? M::channelPressureChange(ch, vel) : [k isEqual:@"poly"] ? M::aftertouchChange(ch, note, vel)
                         : [k isEqual:@"cc"] ? M::controllerEvent(ch, note, vel) : [k isEqual:@"on"] ? M::noteOn(ch, note, (juce::uint8) vel) : M::noteOff(ch, note, (juce::uint8) vel), [e[@"click"] intValue] });
    }
    std::stable_sort(plan.begin(), plan.end(), [](const Ev& a, const Ev& b) { return a.click != b.click ? a.click < b.click : a.ms < b.ms; });
    _virtualPending += (int) plan.size(); __unsafe_unretained OBJEngineCore* me = self;       // lives as long as the process
    std::thread([me, target, mirror = target->name == "OBJ Virtual MIDI", plan = std::move(plan)] {
        const auto t0 = std::chrono::steady_clock::now();
        const int64_t heard = objvirtual::state().clicks.load();       // `click` n: from the moment the n-th click to come is heard
        for (auto& ev : plan) {
            objvirtual::waitExactly((ev.click > 0 ? objvirtual::waitForClick(heard + ev.click - 1) : t0) + std::chrono::duration_cast<std::chrono::steady_clock::duration>(std::chrono::duration<double, std::milli>(ev.ms)));
            @autoreleasepool { [me midiFrom:target.get() message:ev.m mirror:mirror]; }
            me->_virtualSent++; me->_virtualPending--;
        }
    }).detach();
    return nil;
}
- (BOOL)sendComputerKeyboardNote:(NSInteger)note velocity:(NSInteger)velocity on:(BOOL)on {
    if (note < 0 || note > 127) return NO;
    for (auto& d : _midiList) if (d->name == kOBJComputerKeyboardMidiName) {       // never through « All MIDI Ins »: the keyboard must not leak into a take that listens to it
        [self midiFrom:d.get() message:on ? juce::MidiMessage::noteOn(1, (int) note, (juce::uint8) std::clamp<NSInteger>(velocity, 1, 127)) : juce::MidiMessage::noteOff(1, (int) note) mirror:NO];
        return YES;
    }
    return NO;
}

// MARK: Recording
//
// The recording CLOCK, in seconds, starts at the timeline instant the take starts at and never jumps; the journal says
// where the timeline was. Audio: what the card delivered, less its round trip (rec.rs). MIDI: a note played on the sound
// heard at T is a note at T, so its arrival less the output's latency.

- (BOOL)isRecordingNow { return _recordingActive; }
- (void)setDebugRecordStallMs:(NSInteger)ms { _debugRecordStallMs = ms; }
- (NSInteger)debugRecordStallMs { return _debugRecordStallMs; }
- (void)setAudioInputsArmed:(NSArray<NSDictionary<NSString*, NSNumber*>*>*)inputs {
    if (_recordingActive) return;
    _armedInputs.clear(); for (NSDictionary* d in inputs) _armedInputs.insert({ [d[@"first"] intValue], [d[@"count"] intValue] });
    [self syncInputMonitors];
}
/// The journal from the start of the take to `end`, in seconds: (clock, timeline).
- (std::vector<std::pair<double, double>>)journalTo:(int64_t)end {
    const int64_t c0 = _player->c0.load(); if (c0 == INT64_MIN || end <= c0) return {};
    std::vector<int64_t> j(2 * 4096); const int k = std::min(4096, op_map_journal(_player->x.map, c0, end, j.data(), 4096));
    std::vector<std::pair<double, double>> out; for (int i = 0; i < k; ++i) out.push_back({ (double) (j[1] + j[(size_t) (2 * i)] - c0) / _player->sr, (double) j[(size_t) (2 * i + 1)] / _player->sr });
    return out;
}
static NSArray* rustJournal(const std::vector<std::pair<double, double>>& j) { NSMutableArray* a = [NSMutableArray array]; for (auto& p : j) [a addObject:@{ @"clock": @(p.first), @"timeline": @(p.second) }]; return a; }
- (NSArray<NSDictionary<NSString*, NSNumber*>*>*)lastRecordJournal { return _lastJournal ?: @[]; }
- (NSArray<NSDictionary<NSString*, NSNumber*>*>*)recordJournalNow { return _recordingActive ? rustJournal([self journalTo:_player->card.heard()]) : @[]; }
- (NSDictionary<NSString*, NSNumber*>*)recordPassNow {
    const auto j = _recordingActive ? [self journalTo:_player->card.heard()] : std::vector<std::pair<double, double>>(); if (j.empty()) return nil;
    return @{ @"start": @(j.back().second), @"clock": @(j.back().first), @"laps": @((NSInteger) j.size() - 1) };
}

- (NSString* _Nullable)startRecordingInputs:(NSArray<NSDictionary<NSString*, id>*>*)inputs {
    if (_recordingActive) return @"already recording";
    if (inputs.count == 0) return @"no input to record";
    const NSInteger stall = _debugRecordStallMs; _debugRecordStallMs = 0;
    std::vector<oprust::Take> takes; std::vector<std::pair<std::string, std::string>> zones;
    for (NSDictionary* d in inputs) {
        if (NSString* dev = d[@"midi"]) { NSString* zone = d[@"zone"]; if (zone.length == 0) return @"a MIDI input has no zone"; zones.push_back({ zone.UTF8String, dev.UTF8String }); continue; }
        NSString* path = d[@"path"]; if (path.length == 0) return @"an input has no file";
        takes.push_back({ path.UTF8String, [d[@"first"] intValue], [d[@"count"] intValue] });
    }
    if (!takes.empty() && ![self audioInputsOpen]) return @"the inputs are closed";
    for (auto& z : zones) if (auto it = _zones.find(z.first); it == _zones.end() || it->second != z.second || !_midi.count(z.second)) return @"a MIDI zone is not armed on its input";
    for (auto& t : takes) if (![self isLiveInputFirst:t.first count:t.count]) return @"an input is not on the card";
    auto* dev = _cards->getCurrentAudioDevice(); if (!dev || !_player->ready.load()) return @"no playback context";
    [self fitPlayerToCard];
    _takeLatency = dev->getOutputLatencyInSamples() + _player->card.D; _player->x.delay = dev->getInputLatencyInSamples() + _takeLatency;
    for (auto& t : takes) juce::File(juce::String::fromUTF8(t.path.c_str())).getParentDirectory().createDirectory();
    if (!_player->arm(takes)) return @"the transport could not start recording";
    _takeZones = zones; _recordCard = objRecordCardSignature(*_cards);
    for (auto& z : zones) if (auto it = _midiActivity.find(z.second); it != _midiActivity.end()) it->second->setCapturing(true);
    { std::lock_guard<std::mutex> g(_midiLock); _midiTaken.clear(); _midiTaken.reserve(1 << 14); _midiTaking = true; }
    if (!takes.empty()) [self audioInputRecordPeaksDb];                          // the first read starts from silence
    _recordingActive = true;
    _recordPress = juce::Time::getMillisecondCounterHiRes(); NSLog(@"[REC] +0.0 ms press: %d input(s), playing=%d pos=%.6f card=%s", (int) takes.size(), (int) _player->playing, [self currentPlaybackPosition], _recordCard.toRawUTF8());
    for (auto& t : takes) NSLog(@"[REC] +%.1f ms aboutToStart input %d", juce::Time::getMillisecondCounterHiRes() - _recordPress, t.first);
    // The press has just muted the takes below: from a stop, the transport starts once the engine has read that.
    if (!_player->playing && _onNeedsDocument && _isDocumentInFlight) { _takeWaits = YES; _onNeedsDocument(); [self startTakeWhenRead:300]; } else _player->play(true);
    NSLog(@"[REC] rust: %d input(s), %d zone(s), round trip %lld samples, card=%s", (int) takes.size(), (int) zones.size(), (long long) _player->x.delay, _recordCard.toRawUTF8());
    if (stall > 0) usleep((useconds_t) stall * 1000);
    return nil;
}
/// 3 s at most: a document that never comes must not hold a recording back.
- (void)startTakeWhenRead:(int)left {
    if (!_takeWaits) return;
    if (left == 0 || !_isDocumentInFlight()) { [self startWaitingTake]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self startTakeWhenRead:left - 1]; });
}
/// A stop that comes while the take still waits for the document: the take starts, then ends. One that never began would be waited for for ever.
- (void)startWaitingTake { if (_takeWaits) { _takeWaits = NO; _player->play(true); } }
- (void)stopRecordingKeepingPlayback { if (_recordingActive) { [self startWaitingTake]; _player->post({ Player::kCut }); [self finishRecording]; } }
- (void)stopRecordingIfActive { if (_recordingActive) [self stop]; }
- (void)stopRecordingIfCardChanged {
    if (!_recordingActive) return;
    const auto now = objRecordCardSignature(*_cards); const bool changed = now != _recordCard;
    NSLog(@"[REC] +%.1f ms device-change broadcast: was [%s] now [%s] -> %s", juce::Time::getMillisecondCounterHiRes() - _recordPress, _recordCard.toRawUTF8(), now.toRawUTF8(), changed ? "STOP" : "keep recording");
    if (changed) [self stop];
}
- (void)debugBroadcastAudioDeviceChange { _cards->sendChangeMessage(); }

/// The end has been asked of the session: waits for what is still on its way through the card, then hands the takes over.
- (void)finishRecording {
    _recordingActive = false; _takeWaits = NO;
    for (auto& [k, a] : _midiActivity) a->setCapturing(false);
    const double sr = _player->sr; NSLog(@"[REC] +%.1f ms aboutToStop pos=%.3f", juce::Time::getMillisecondCounterHiRes() - _recordPress, [self currentPlaybackPosition]);
    auto origin = [&] { const int64_t c0 = _player->c0.load(); if (c0 == INT64_MIN) return 0.0; const auto j = [self journalTo:std::max(c0, _player->c1.load()) + 1]; return j.empty() ? 0.0 : j.front().first; };
    const auto files = _player->x.run.takes; const auto frames = _player->closeRec([&] { return (int64_t) std::llround(origin() * sr); });
    decltype(_midiTaken) midi; { std::lock_guard<std::mutex> g(_midiLock); _midiTaking = false; midi.swap(_midiTaken); }
    NSMutableArray* takes = [NSMutableArray array];
    if (const int64_t c0 = _player->c0.load(), c1 = std::max(c0, _player->c1.load()); c0 != INT64_MIN) {
        const auto journal = [self journalTo:std::max(c1, c0 + 1)]; const double origin = journal.empty() ? 0.0 : journal.front().first;
        [_lastJournal release]; _lastJournal = [rustJournal(journal) retain];
        auto at = [&](int64_t c) { return origin + (double) (c - c0) / sr; };
        for (size_t i = 0; i < files.size(); ++i) if (frames[i] > 0) [takes addObject:@{ @"first": @(files[i].first), @"count": @(files[i].count), @"path": rustNS(juce::String::fromUTF8(files[i].path.c_str())), @"origin": @(origin), @"length": @((double) frames[i] / sr), @"sampleRate": @(sr) }];
        for (size_t i = 0; i < files.size(); ++i) if (frames[i] > 0) NSLog(@"[REC] +%.1f ms finished input %d (%lld samples) origin=%.4f", juce::Time::getMillisecondCounterHiRes() - _recordPress, files[i].first, (long long) frames[i], origin); else NSLog(@"[REC] +%.1f ms finished input %d NO CLIP", juce::Time::getMillisecondCounterHiRes() - _recordPress, files[i].first);
        if (c1 > c0) for (auto& [zone, device] : _takeZones) {
            NSMutableArray* notes = [NSMutableArray array]; NSMutableArray* expressions = [NSMutableArray array]; std::map<int, std::pair<int64_t, int>> held;
            auto close = [&](int key, int64_t c) { auto it = held.find(key); if (it == held.end()) return; [notes addObject:@{ @"pitch": @(key & 127), @"start": @(at(it->second.first)), @"end": @(at(std::max(c, it->second.first + 1))), @"velocity": @(it->second.second) }]; held.erase(it); };
            for (auto& m : midi) {
                if (m.device != device) continue; const int64_t c = m.clock - _takeLatency; if (c < c0 || c >= c1) continue;
                const int kind = m.b[0] & 0xf0, key = (m.b[0] & 15) << 7 | m.b[1]; NSString* e = nil; int v = m.b[2];
                if (kind == 0x90 && v > 0) { close(key, c); held[key] = { c, v }; }
                else if (kind == 0x80 || kind == 0x90) close(key, c);
                else if (kind == 0xe0) { e = @"bend"; v = m.b[1] | m.b[2] << 7; }
                else if (kind == 0xd0) { e = @"pressure"; v = m.b[1]; }
                else if (kind == 0xa0) e = [NSString stringWithFormat:@"poly%d", m.b[1]];
                else if (kind == 0xb0 && m.b[1] > 0 && m.b[1] < 120 && m.b[1] != 32) e = [NSString stringWithFormat:@"cc%d", m.b[1]];       // the bank and the channel modes: left out
                if (e) [expressions addObject:@{ @"kind": e, @"time": @(at(c)), @"value": @(v) }];
            }
            while (!held.empty()) close(held.begin()->first, c1);
            // The same, as it came, for the MPE (@see RecordedMidi): what the controller had announced, then what was played. A value set
            // before the first sample is kept, a note is not.
            struct Raw { double t; uint8_t b[8]; }; std::vector<Raw> raw;
            auto add = [&](double t, int a, int b, int c) { raw.push_back({ t, { (uint8_t) a, (uint8_t) b, (uint8_t) c } }); };
            { std::lock_guard<std::mutex> g(_midiLock); if (auto it = _midi.find(device); it != _midi.end())
                for (int number : { 6, 0 }) for (auto& [k, v] : it->second->said) if (k.first == number) { add(origin, 0xb0 | k.second, 101, 0); add(origin, 0xb0 | k.second, 100, number); add(origin, 0xb0 | k.second, 6, v); } }
            for (auto& m : midi) if (const int64_t c = m.clock - _takeLatency; m.device == device && c < c1 && (c >= c0 || (m.b[0] & 0xf0) > 0x90)) add(at(c), m.b[0], m.b[1], m.b[2]);
            [notes sortUsingDescriptors:@[ [NSSortDescriptor sortDescriptorWithKey:@"start" ascending:YES] ]];
            [takes addObject:@{ @"zone": rustNS(juce::String(zone)), @"device": rustNS(juce::String(device)), @"origin": @(origin), @"length": @((double) (c1 - c0) / sr), @"notes": notes, @"expressions": expressions, @"messages": [NSData dataWithBytes:raw.data() length:raw.size() * sizeof(Raw)] }];
        }
        NSMutableString* points = [NSMutableString string]; for (auto& p : journal) [points appendFormat:@" (%.6f,%.6f)", p.first, p.second];
        NSLog(@"[REC] +0.0 ms journal: %zu point(s), stock-clock rebases 0 (last 0 samples) (clock,timeline):%@", journal.size(), points);      // the scenarios read this line
    }
    if (_midiScanLate) [self scanMidi];
    [self syncInputMonitors];
    if (_onRecordingFinished) _onRecordingFinished(takes);
}

// MARK: A controller wins over a curve, until the transport next starts (@see OBJEngineCore.h)
//
// A held curve is left out of the document: the parameter falls back on its own value, the one the controller has just
// written. A render reads a document of its own: it never sees a hold.

static juce::String rustHeld(NSString* uuid, OBJAutomationTarget target, NSString* key, NSString* param) {
    static const char* names[] = { "volume", "pan", "send", "plugin" };
    return target == OBJAutomationTargetPlugin ? "plugin:" + rustJ(key) + ":" + rustJ(param) : rustJ(uuid) + ":" + names[target] + (target == OBJAutomationTargetSend ? ":" + rustJ(key) : juce::String());
}
static juce::String rustHeld(const juce::var& object, const juce::var& lane) {
    const auto p = lane["param"]; const auto type = p["type"].toString();
    return type == "plugin" ? "plugin:" + p["pluginKey"].toString() + ":" + p["paramID"].toString() : object["id"].toString() + ":" + type + (type == "send" ? ":" + p["auxID"].toString() : juce::String());
}
/// Calls `f(object, lanes)` for every object of the document that carries curves.
static void rustLanes(const juce::var& v, const std::function<void(const juce::var&, juce::Array<juce::var>&)>& f) {
    if (auto* a = v.getArray()) { for (auto& x : *a) if (x.isObject() || x.isArray()) rustLanes(x, f); return; }
    auto* o = v.getDynamicObject(); if (!o) return;
    if (auto* lanes = v["automation"].getArray()) f(v, *lanes);
    for (auto& p : o->getProperties()) if (p.value.isObject() || p.value.isArray()) rustLanes(p.value, f);
}
- (void)liftHeldLanes:(const juce::var&)doc {
    if (_heldLanes.empty()) return;
    rustLanes(doc, [&](const juce::var& object, juce::Array<juce::var>& lanes) { lanes.removeIf([&](const juce::var& l) { return _heldLanes.count(rustHeld(object, l)) > 0; }); });
}
- (void)setAutomationOverride:(BOOL)on forObject:(NSString*)uuid target:(OBJAutomationTarget)target targetKey:(NSString*)key paramID:(NSString*)param {
    const auto k = rustHeld(uuid, target, key, param);
    if (on ? _heldLanes.insert(k).second : _heldLanes.erase(k) > 0) [self needDocument];
}
- (void)clearAutomationOverrides { if (_heldLanes.empty()) return; _heldLanes.clear(); [self needDocument]; }
- (NSInteger)automationOverrideCount { return (NSInteger) _heldLanes.size(); }
- (NSDictionary<NSString*, NSNumber*>*)automationParamProbeForObject:(NSString*)uuid target:(OBJAutomationTarget)target targetKey:(NSString*)key paramID:(NSString*)param {
    const auto& doc = _player->last; const int node = doc ? doc->find(rustJ(uuid)) : -1; if (node < 0) return nil;
    const auto k = rustHeld(uuid, target, key, param); const bool held = _heldLanes.count(k) > 0; const auto& n = doc->plan.nodes[(size_t) node];
    float value = 0, lo = 0, hi = 1; int points = 0;
    if (target == OBJAutomationTargetPlugin) {
        auto* h = [self held:key]; if (!h) return nil;
        auto a = std::find_if(h->params.begin(), h->params.end(), [&](auto& a) { return a.id == rustJ(param); }); if (a == h->params.end()) return nil;
        value = oprust::Rack::value(*h, *a); lo = a->lo; hi = a->hi;
    } else if (target == OBJAutomationTargetSend) return nil;
    else value = target == OBJAutomationTargetPan ? n.pan : n.gain_db;
    // The curve, from the document the app gave last (a hold does not take it away from there).
    rustLanes(juce::JSON::parse(juce::String::fromUTF8((const char*) _json.bytes, (int) _json.length)), [&](const juce::var& object, juce::Array<juce::var>& lanes) {
        for (auto& l : lanes) if (rustHeld(object, l) == k) if (auto* q = l["points"].getArray(); q && !q->isEmpty()) {
            points = q->size(); if (held) return;
            std::vector<OPPoint> v; for (auto& p : *q) v.push_back({ (double) p["t"], (float) (double) p["v"], (float) (double) p["c"] });
            std::stable_sort(v.begin(), v.end(), [](auto& a, auto& b) { return a.t < b.t; });
            value = op_curve_value(v.data(), (int32_t) v.size(), [self currentPlaybackPosition] - ((bool) object["isInfinite"] ? 0.0 : (double) object["startTime"]));
            if (target == OBJAutomationTargetPlugin) value = lo + value * (hi - lo);
        }
    });
    return @{ @"value": @(value), @"bypassed": @((BOOL) held), @"points": @(points) };
}
