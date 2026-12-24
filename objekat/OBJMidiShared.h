//
//  OBJMidiShared.h
//
//  The part of the MIDI that is no engine's: the feedback outputs, what the inputs have been playing, the messages a
//  mapping owns. Included INSIDE each @implementation (no guard, on purpose), which gives it `_midiActivity` (by device
//  id, @see OBJMidiActivityCore) and `_controlFilter` (@see OBJControlMidiGate).
//

// Feedback outputs (MIDI mapping, step 2). Main thread only: no lock.
static std::map<juce::String, std::unique_ptr<juce::MidiOutput>>& objFeedbackOutputs() {
    static std::map<juce::String, std::unique_ptr<juce::MidiOutput>> outs;
    return outs;
}

- (NSArray<NSDictionary<NSString*, NSString*>*>*)midiOutputDevices {
    NSMutableArray* result = [NSMutableArray array];
    for (const auto& d : juce::MidiOutput::getAvailableDevices())
        [result addObject:@{ @"identifier": [NSString stringWithUTF8String:d.identifier.toRawUTF8()],
                             @"name": [NSString stringWithUTF8String:d.name.toRawUTF8()] }];
    return result;
}

- (BOOL)sendMidiToOutput:(NSString*)identifier status:(int)status data1:(int)data1 data2:(int)data2 {
    const juce::String key (identifier.UTF8String);
    auto& outs = objFeedbackOutputs();
    auto it = outs.find (key);
    if (it == outs.end() || it->second == nullptr) {
        auto out = juce::MidiOutput::openDevice (key);
        if (out == nullptr) return NO;
        it = outs.insert_or_assign (key, std::move (out)).first;
    }
    it->second->sendMessageNow (juce::MidiMessage (juce::jlimit (0x80, 0xEF, status),
                                                   juce::jlimit (0, 127, data1), juce::jlimit (0, 127, data2)));
    return YES;
}

- (void)closeMidiOutputs {
    objFeedbackOutputs().clear();
}

- (NSDictionary<NSString*, NSNumber*>*)midiInputActivity {
    NSMutableDictionary* result = [NSMutableDictionary dictionary];
    for (auto& kv : _midiActivity) {
        const int v = kv.second->peak.exchange(0);
        if (v > 0) result[[NSString stringWithUTF8String:kv.first.c_str()]] = @(v);
    }
    return result;
}

// The note events of the MIDI devices a recording listens to, since the last drain (L11): per device id, oldest first,
// each `{pitch, velocity, on, age_ms}` — the age is counted at THIS call, so that the receiver dates them from its own
// clock. Empty unless a recording is running (the listeners keep nothing otherwise). Main thread; the producers only
// ever try the lock (@see OBJMidiActivity), so a drain cannot make a MIDI thread wait.
- (NSDictionary<NSString*, NSArray<NSDictionary<NSString*, NSNumber*>*>*>*)drainLiveRecordMidi {
    NSMutableDictionary* result = [NSMutableDictionary dictionary];
    // Reserved here, once, so that `drain` never reallocates while it holds the spin lock (a producer that finds the
    // lock busy drops its event).
    std::vector<OBJLiveMidiEvent> events;
    events.reserve(OBJMidiActivityCore::kLiveRing);
    const double now = juce::Time::getMillisecondCounterHiRes();
    for (auto& kv : _midiActivity) {
        if (!kv.second->capturing.load(std::memory_order_relaxed)) continue;
        kv.second->drain(events);
        if (events.empty()) continue;
        NSMutableArray* list = [NSMutableArray arrayWithCapacity:events.size()];
        for (const auto& e : events)
            [list addObject:@{ @"pitch": @((int) e.pitch), @"velocity": @((int) e.velocity), @"on": @(e.on),
                               @"age_ms": @(std::max(0.0, now - e.ms)) }];
        result[[NSString stringWithUTF8String:kv.first.c_str()]] = list;
    }
    return result;
}

// MARK: Control mapping — MIDI (docs/plan_midi_mapping.md 2.3 / 2.4, increment 2)
//
// The filter itself is `OBJControlMidiFilter` (above, the adapter of engine patch 0052) over `objctl::FilterCore`
// (OBJControlMidiFilter.h, where the rules are). What is here is the main thread's half: the snapshot that says which
// sources are mapped, and the drain that hands the consumed messages to Swift.

- (void)setControlMidiSnapshot:(NSArray<NSDictionary<NSString*, id>*>*)entries learning:(BOOL)learning {
    if (!_controlFilter) return;
    auto snap = std::make_shared<objctl::Snapshot>();
    snap->learning = learning;
    auto fill = [](std::bitset<objctl::kSlots>& bits, id list) {
        if (![list isKindOfClass:[NSArray class]]) return;
        for (id n in (NSArray*)list) {
            if (![n isKindOfClass:[NSNumber class]]) continue;
            const NSInteger slot = [n integerValue];
            if (slot >= 0 && slot < objctl::kSlots) bits.set((size_t) slot);
        }
    };
    for (NSDictionary* e in entries) {
        NSString* dev = e[@"device"];
        if (![dev isKindOfClass:[NSString class]] || dev.length == 0) continue;
        objctl::DeviceSources s;
        s.id = std::string([dev UTF8String]);
        fill(s.cc, e[@"cc"]);
        fill(s.notes, e[@"notes"]);
        _controlFilter->core.prepareDevice(s.id);          // so that the message thread never makes a state
        snap->devices.push_back(std::move(s));
    }
    _controlFilter->core.setSnapshot(snap);
}

- (void)drainControlMidi {
    if (!_controlFilter) return;
    auto& core = _controlFilter->core;
    auto& events = core.takePending();
    if (events.empty()) { core.releasePending(); return; }
    core.coalesce(events);
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:events.size()];
    for (const auto& e : events) {
        NSString* kind = e.kind == objctl::Kind::cc ? @"cc" : e.kind == objctl::Kind::noteOn ? @"on" : @"off";
        [out addObject:@{ @"device": [NSString stringWithUTF8String:e.device->id.c_str()],
                          @"kind": kind,
                          @"channel": @((int) e.channel),
                          @"number": @((int) e.number),
                          @"value": @((int) e.value),
                          @"t": @((double) e.timeNs / 1.0e9) }];
    }
    core.noteDelivered(events.size());
    core.releasePending();
    if (self.onControlMidiEvents) self.onControlMidiEvents(out);
}

- (NSDictionary<NSString*, id>*)controlMidiFilterStatus {
    if (!_controlFilter) return @{ @"installed": @NO };
    auto& core = _controlFilter->core;
    const auto snap = core.currentSnapshot();
    NSMutableArray* devices = [NSMutableArray array];
    for (const auto& d : snap->devices)
        [devices addObject:@{ @"id": [NSString stringWithUTF8String:d.id.c_str()],
                              @"cc": @((int) d.cc.count()), @"notes": @((int) d.notes.count()) }];
    NSMutableArray* helds = [NSMutableArray array];
    for (const auto& s : core.devicesSeen())
        if (s.second > 0) [helds addObject:@{ @"id": [NSString stringWithUTF8String:s.first.c_str()], @"held": @(s.second) }];
    const auto c = core.counters();
    return @{ @"installed": @YES, @"learning": @(snap->learning), @"devices": devices, @"held_notes": helds,
              @"consumed": @(c.consumed), @"passed": @(c.passed), @"ignored": @(c.ignored), @"dropped": @(c.dropped),
              @"coalesced": @(c.coalesced), @"delivered": @(c.delivered), @"queued": @(core.queued()) };
}

- (void)resetControlMidiCounters {
    if (_controlFilter) _controlFilter->core.resetCounters();
}
