//
//  OBJRustMeters.h
//  Included INSIDE the @implementation of OBJRustEngine.mm: the levels and the loudness the app polls. Main thread. The
//  scales and the zeros are those of OBJEngineCore (@see its `audioLevelForPluginKey:`).
//

/// The highest level HEARD since the last read (a second at most), in dB.
- (float)heardDb:(const void*)meter { return juce::Decibels::gainToDecibels(op_meter_read(meter, _player->x.now.load(), (int64_t) _player->sr)); }

/// The Main is read BEFORE its own fader, a stem after its own: that is where Tracktion's meters sit.
- (float)audioLevelForMaster { return [self busLevel:"main"]; }
- (float)audioLevelForStem:(NSString*)stemID { return stemID ? [self busLevel:"stem " + rustJ(stemID)] : 0.0f; }
- (float)busLevel:(const juce::String&)name {
    auto it = _taps->stems.find(name); if (it == _taps->stems.end()) return 0.0f;
    return juce::jlimit(0.0f, 1.0f, ([self heardDb:it->second.meter] + 60.0f) / 60.0f);
}

- (void)setMeteredPluginKeys:(NSArray<NSString*>*)keys forOwner:(NSString*)owner {
    if (!owner) return;
    std::set<juce::String> set; for (NSString* k in keys) if (k.length) set.insert(rustJ(k));
    _taps->want(owner.UTF8String, std::move(set));
}
- (float)audioLevelForPluginKey:(NSString*)key forObjectID:(NSString*)uuid {
    if (!key || !_taps->wanted.count(rustJ(key))) return 0.0f;
    if (auto* h = [self held:key]; !h || (uuid && h->owner.isNotEmpty() && h->owner != rustJ(uuid))) return 0.0f;      // gone, or a duplicated id another host plays
    auto it = _taps->plugins.find(rustJ(key)); if (it == _taps->plugins.end()) return 0.0f;                           // no document has played it yet
    auto& l = it->second; const double now = juce::Time::getMillisecondCounterHiRes();
    if (now - l.readAt < 15.0) return l.value;                                                                       // two views on one key do not steal each other's peaks
    l.readAt = now; l.value = juce::jlimit(0.0f, 1.0f, ([self heardDb:l.meter] + 60.0f) / 66.0f);
    // Stopped means silence, except where an input is heard: it lives while the transport is stopped.
    if (![self isCurrentlyPlaying] && !(uuid && _hosts.count(uuid.UTF8String))) l.value = 0;
    return l.value;
}

// MARK: Around a plugin: the gain match, the input watch

/// The trims themselves come with the document; only the measurement is asked for here.
- (void)setPluginLoudnessMeasuring:(NSString*)key enabled:(BOOL)on {
    if (!key) return; auto it = _taps->ears.find(rustJ(key)); if (!on && (it == _taps->ears.end() || !it->second->asked)) return;
    auto& st = _taps->listen(rustJ(key)).state;
    if (on && !st.measuring.load()) st.resetGeneration.fetch_add(1);
    st.measuring.store(on);
}
- (NSDictionary<NSString*, NSNumber*>*)pluginLoudnessReading:(NSString*)key seconds:(double)seconds {
    auto it = _taps->ears.find(rustJ(key)); if (it == _taps->ears.end() || !it->second->asked) return nil;
    const auto r = objProbeLoudness(it->second->state, seconds);
    return @{ @"blocks": @(r.kept), @"total": @((long long) r.written), @"input_lufs": @(r.input), @"output_lufs": @(r.output) };
}
/// The plugin's OWN bypass parameter: while it is on, nothing is measured.
- (BOOL)refreshProbeBypass:(NSString*)key {
    auto* h = [self held:key]; auto* bp = h && h->p && !h->internal ? h->p->getBypassParameter() : nullptr;
    const bool on = bp && bp->getValue() >= 0.5f;
    if (auto it = _taps->ears.find(rustJ(key)); it != _taps->ears.end()) it->second->state.pluginBypassed.store(on, std::memory_order_relaxed);
    return on;
}
- (void)setPluginInputWatch:(NSString*)key enabled:(BOOL)on {
    if (!key) return; auto it = _taps->ears.find(rustJ(key)); if (!on && (it == _taps->ears.end() || !it->second->asked)) return;
    auto& st = _taps->listen(rustJ(key)).state; if (on) st.resetInputWatch();
    st.watchingInput.store(on);
}
/// A chain of this engine always carries two channels: a mono signal reads max_diff = 0, never channels = 1.
- (NSDictionary<NSString*, NSNumber*>*)pluginInputWatchReading:(NSString*)key {
    auto it = _taps->ears.find(rustJ(key)); if (it == _taps->ears.end() || !it->second->asked) return nil; auto& st = it->second->state;
    return @{ @"blocks": @(st.watchBlocks.load()), @"channels_min": @(st.watchChannelsMin.load()), @"channels_max": @(st.watchChannelsMax.load()),
              @"peak_l": @(st.watchPeakL.load()), @"peak_r": @(st.watchPeakR.load()), @"max_diff": @(st.watchMaxDiff.load()), @"probe_installed": @YES };
}

/// There is no clip to read back here: the app keeps its own time.
- (double)getClipStartTimeForID:(NSString*)uuid { return -1.0; }
