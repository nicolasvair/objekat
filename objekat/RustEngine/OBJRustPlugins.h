//
//  OBJRustPlugins.h
//  objekat
//
//  The plugins of the Rust engine, seen from the app. Included INSIDE the @implementation of OBJRustEngine.mm, and only
//  there. Main thread. The instance is the authority on its own settings (@see rack.h): the document never lays a state.
//

- (oprust::Held*)held:(NSString*)key { return _rack->find(rustJ(key)).get(); }
- (NSNumber*)pluginLatency:(NSString*)key { auto* h = [self held:key]; return h && h->p ? @(h->p->getLatencySamples()) : nil; }
/// Asks the app for a document, once per turn: what has just changed is heard through the graph only.
- (BOOL)isDocumentAsked { return _askedDocument; }
- (void)needDocument {
    if (_askedDocument) return;
    _askedDocument = YES;
    dispatch_async(dispatch_get_main_queue(), ^{ _askedDocument = NO; if (_onNeedsDocument) _onNeedsDocument(); });
}
/// Ten times a second: what the plugins' own threads and hands have left, and ONE slow thing (an opening or a closing).
- (void)tendPlugins {
    if (_bulk > 0) return;
    ++_tends;
    [self tendHosts];
    for (auto& [key, h] : _rack->all) {
        if (!h->p) continue;
        if (h->reshaped.exchange(false)) { oprust::Rack::list(*h); if (const int l = h->p->getLatencySamples(); l != h->lag) { h->lag = l; [self needDocument]; } }
        if (const int i = h->grabbed.exchange(-1); i >= 0 && h->watched && _onPluginParamTouched && ![self drivenIn:key].count(i))
            for (auto& a : h->params) if (a.index == i) { _onPluginParamTouched(rustNS(key), rustNS(a.id), oprust::Rack::value(*h, a)); break; }
        if (h->group.isNotEmpty() && (h->hand.load() || h->watched || [self isEditorOpen:key])) {
            if (_rack->follow(*h, [self drivenIn:key])) _authority[h->group] = h->key;
            if (_tends % 5 == 0) [self spread:*h how:oprust::Rack::Tick];
        }
    }
    if (!_contentWatched.empty()) { bool any = false; for (auto& [k, h] : _rack->all) if (_contentWatched.count(h->owner)) any |= h->stirred.exchange(false); if (any && _onConsolidateEditParamChanged) _onConsolidateEditParamChanged(); }
    [self releaseStalePlaybackGraph];
    [self tendARA];
    if (_rack->closeOne() || _bay->closeOne()) return;
    if (auto h = _rack->next()) _rack->open(*h);
}
/// The parameters a curve drives in what plays now: their moves are nobody's gesture.
- (std::set<int>)drivenIn:(const juce::String&)key {
    std::set<int> out;
    if (_player->last) for (auto& d : _player->last->plan.plugins) if (d.uid == key) for (auto& a : d.autos) out.insert(a.index);
    return out;
}
- (NSArray<NSString*>*)spread:(oprust::Held&)h how:(oprust::Rack::Push)how {
    NSMutableArray* out = [NSMutableArray array];
    bool spoke = false; for (auto& k : _rack->spread(h, how, spoke)) [out addObject:rustNS(k)];
    if (spoke || out.count > 0) _authority[h.group] = h.key;
    if (out.count > 0 && _onLinkedPluginStateSynced) _onLinkedPluginStateSynced(rustNS(h.key), out);
    return out;
}

// MARK: The catalogue

- (NSArray<NSDictionary*>*)availablePlugins {
    NSMutableArray* all = [NSMutableArray array];
    for (NSDictionary* d in objBuiltInPlugins()) { NSMutableDictionary* e = [NSMutableDictionary dictionaryWithDictionary:d]; e[@"isInstrument"] = @NO; e[@"isARA"] = @NO; [all addObject:e]; }
    [all addObjectsFromArray:objExternalCatalogue(_known)];
    return all;
}
- (BOOL)hasCachedPlugins { return [[NSUserDefaults standardUserDefaults] objectForKey:kOBJPluginCacheKey] != nil; }
- (void)clearPluginCache { [[NSUserDefaults standardUserDefaults] removeObjectForKey:kOBJPluginCacheKey]; }
- (void)scanPluginsWithCompletion:(void (^)(NSArray<NSDictionary*>*))completion { [self scanPluginsWithProgress:nil completion:completion]; }
- (void)scanPluginsWithProgress:(void (^)(NSString*, NSInteger, NSInteger))progress completion:(void (^)(NSArray<NSDictionary*>*))completion {
    void (^told)(NSString*, NSInteger, NSInteger) = [[progress copy] autorelease];
    void (^done)(NSArray<NSDictionary*>*) = [[completion copy] autorelease];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        objScanPlugins(_known, objScanOnMain(told));
        dispatch_async(dispatch_get_main_queue(), ^{
            if (auto x = _known.createXml()) [[NSUserDefaults standardUserDefaults] setObject:rustNS(x->toString()) forKey:kOBJPluginCacheKey];
            if (done) done([self availablePlugins]);
        });
    });
}

// MARK: Who is there

- (BOOL)hold:(NSDictionary*)e key:(NSString*)key owner:(NSString*)owner state:(NSString* _Nullable)xml instrument:(BOOL)instrument renew:(BOOL)renew {
    if (auto* h = [self held:key]; h && !renew && h->owner.isNotEmpty() && h->owner != rustJ(owner)) { ++_foreign; return YES; }     // a duplicated id: the first host keeps it
    if (!_rack->hold(rustJ(key), rustJ(owner), rustJ(e[@"identifier"]), rustJ(e[@"format"]), rustJ(e[@"name"]), rustJ(xml), instrument, renew)) return NO;
    if (_rack->missed.erase(rustJ(key)) > 0) [self needDocument];      // a late document went without it: the next one has it
    // Out of a load, a plugin is there when the gesture returns: its parameters and its window can be asked for at once.
    if (_bulk == 0) _rack->open(*[self held:key], 3000);
    return YES;
}
- (void)holdTree:(NSArray<NSDictionary*>*)tree owner:(NSString*)owner seen:(NSMutableSet<NSString*>*)seen failed:(NSMutableArray<NSString*>*)failed {
    for (NSDictionary* e in tree) {
        NSString* kind = e[@"kind"];
        if ([kind isEqual:@"rack"]) { for (NSArray* v in e[@"voices"]) [self holdTree:v owner:owner seen:seen failed:failed]; }
        else if ([kind isEqual:@"fxlink"]) [self holdTree:e[@"plugins"] owner:owner seen:seen failed:failed];
        else if ([kind isEqual:@"plugin"] && e[@"id"]) {
            if ([self hold:e key:e[@"id"] owner:owner state:e[@"stateXML"] instrument:NO renew:NO]) [seen addObject:e[@"id"]]; else [failed addObject:e[@"id"]];
        }
    }
}
- (NSArray<NSString*>*)compileUserRackForObjectID:(NSString*)uuid tree:(NSArray<NSDictionary*>*)tree sendChains:(NSArray<NSDictionary*>*)sendChains {
    NSMutableSet* seen = [NSMutableSet set]; NSMutableArray* failed = [NSMutableArray array];
    [self holdTree:tree owner:uuid seen:seen failed:failed];
    for (NSDictionary* c in sendChains) [self holdTree:c[@"plugins"] owner:uuid seen:seen failed:failed];
    for (auto& k : _rack->keysOf(rustJ(uuid))) if (auto h = _rack->find(k); h && !h->instrument && !k.endsWithChar('+') && ![seen containsObject:rustNS(k)]) _rack->park(k);
    [self host:uuid mounted:tree instrument:NO];
    return failed;
}
- (void)parkInstrumentsOf:(NSString*)uuid { for (auto& k : _rack->keysOf(rustJ(uuid))) if (auto h = _rack->find(k); h && h->instrument) _rack->park(k); }
- (void)parkAllOf:(NSString*)uuid { for (auto& k : _rack->keysOf(rustJ(uuid))) _rack->park(k); }

- (NSArray<NSString*>*)setInstruments:(NSArray<NSDictionary*>*)infos forObjectID:(NSString*)uuid {
    [self parkInstrumentsOf:uuid];
    NSMutableArray* out = [NSMutableArray array];
    for (NSDictionary* e in infos) { NSString* key = e[@"pluginKey"]; if (key && [self hold:e key:key owner:uuid state:e[@"stateXML"] instrument:YES renew:YES]) [out addObject:key]; }
    [self host:uuid mounted:infos instrument:YES];
    return out;
}
- (NSString*)setInstrument:(NSDictionary*)info forObjectID:(NSString*)uuid stateXML:(NSString*)xml {
    NSMutableDictionary* e = [NSMutableDictionary dictionaryWithDictionary:info];
    if (xml) e[@"stateXML"] = xml; else [e removeObjectForKey:@"stateXML"];
    return [self setInstruments:@[ e ] forObjectID:uuid].firstObject;
}
- (void)removeInstrumentForObjectID:(NSString*)uuid { [self parkInstrumentsOf:uuid]; [self host:uuid mounted:@[] instrument:YES]; }
- (void)removePlugin:(NSString*)key fromObjectID:(NSString*)uuid { if (auto* h = [self held:key]; h && h->owner == rustJ(uuid)) _rack->park(rustJ(key)); }
- (void)removeSoundObjectWithID:(NSString*)uuid { [self parkAllOf:uuid]; [self forgetClip:uuid]; }
- (void)removeAux:(NSString*)uuid { [self parkAllOf:uuid]; }
- (void)removeGroupFolder:(NSString*)uuid { [self parkAllOf:uuid]; }
- (void)disbandStemBus:(NSString*)uuid memberIDs:(NSArray<NSString*>*)members { [self parkAllOf:uuid]; }
- (void)setMasterStemKey:(NSString*)uuid { if (_mainKey) [self parkAllOf:_mainKey]; [_mainKey autorelease]; _mainKey = [uuid copy]; }
- (NSInteger)foreignPluginKeyRefusals { return _foreign; }

- (void)beginBulkLoad { ++_bulk; }
- (void)endBulkLoad { _bulk = std::max(0, _bulk - 1); }
- (void)beginHoldingParkedPluginsForTab:(NSString*)tag { _rack->tag = rustJ(tag); }
- (void)endHoldingParkedPlugins { _rack->tag = {}; }
- (void)expireParkedPluginsForTab:(NSString*)tag { _rack->let(rustJ(tag), oprust::Rack::kKeepMs); }
- (void)releaseParkedPluginsForTab:(NSString*)tag { _rack->let(rustJ(tag), 0); }

// MARK: Settings and states

- (int)pluginInstanceState:(NSString*)key { auto* h = [self held:key]; return !h ? 0 : [self isolatedError:*h] ? 3 : h->internal || h->p ? 2 : h->error.isNotEmpty() ? 3 : 1; }
- (NSString*)pluginLoadError:(NSString*)key { auto* h = [self held:key]; NSString* off = h ? [self isolatedError:*h] : nil; return off ? off : h && h->error.isNotEmpty() ? rustNS(h->error) : nil; }
/// The curves the ENGINE plays on a plugin, by the place of the setting in `h.params` (its AudioUnit index otherwise: @see curveOf).
- (std::map<int, OPCurve>)curvesOf:(const oprust::Held&)h {
    std::map<int, OPCurve> out; if (!_player->last) return out;
    auto& plan = _player->last->plan;
    for (auto& d : plan.plugins) if (d.uid == h.key) for (auto& a : d.autos) out[a.index] = a.curve;
    if (!h.internal || h.effect) return out;
    std::function<void(const std::vector<oprust::FxDef>&)> walk = [&](auto& list) { for (auto& f : list) { if (f.uid == h.key) for (auto& c : f.curves) out[c.param] = c; for (auto& v : f.voices) walk(v); } };
    for (auto& l : plan.fx) walk(l);
    return out;
}
/// A setting as the hand sees it: on its curve at the playhead, like the instance's own; on its value otherwise.
- (float)value:(const oprust::Held&)h at:(int)i curves:(const std::map<int, OPCurve>&)curves points:(int*)n {
    const auto& a = h.params[(size_t) i]; const auto c = curves.find(a.slot >= 0 ? a.slot : h.internal ? i : a.index);
    if (n) *n = c == curves.end() ? 0 : c->second.num;
    if (c == curves.end() || c->second.num == 0 || oprust::Rack::live(h, a)) return oprust::Rack::value(h, a);
    return juce::jlimit(a.lo, a.hi, op_curve_value(c->second.points, c->second.num, (double) _player->head() / _player->sr));
}
- (NSArray<NSDictionary*>*)getPluginParams:(NSString*)key {
    auto* h = [self held:key]; NSMutableArray* out = [NSMutableArray array]; if (!h) return out;
    const auto curves = [self curvesOf:*h];
    for (int i = 0; i < (int) h->params.size(); ++i) {
        const auto& a = h->params[(size_t) i]; int n = 0; const float v = [self value:*h at:i curves:curves points:&n];
        [out addObject:@{ @"name": rustNS(a.name), @"paramID": rustNS(a.id), @"value": @(v), @"curvePoints": @(n), @"minValue": @(a.lo), @"maxValue": @(a.hi), @"valueAsString": rustNS(oprust::Rack::text(*h, a, v)) }];
    }
    return out;
}
- (void)setPluginParam:(NSString*)key index:(int)index value:(float)value {
    auto* h = [self held:key]; if (!h) return;
    bool graph = oprust::Rack::set(*h, index, value);
    if (h->group.isNotEmpty()) { _authority[h->group] = h->key; for (auto& o : _rack->kin(*h)) { graph |= oprust::Rack::set(*o, index, value); ++_rack->carried; o->laid = oprust::Rack::nowMs(); } }
    if (graph) [self needDocument];
}
- (float)pluginParamValue:(NSString*)key index:(int)index { auto* h = [self held:key]; return h && index >= 0 && index < (int) h->params.size() ? [self value:*h at:index curves:[self curvesOf:*h] points:nullptr] : NAN; }

- (NSString*)state:(NSString*)key cached:(BOOL)cached {
    auto* h = [self held:key]; if (!h || h->owner.isEmpty()) return nil;      // nobody declared it: a document opened it, its settings are nobody's
    const juce::String x = _rack->state(*h, cached, [self isEditorOpen:h->key]); return x.isEmpty() ? nil : rustNS(x);
}
- (NSString*)getPluginStateXML:(NSString*)key { return [self state:key cached:NO]; }
- (NSString*)getPluginStateXMLForUndo:(NSString*)key {
    if (auto* h = [self held:key]) { if (!_stateCacheOff && h->xml.isNotEmpty() && !h->dirty.load() && ![self isEditorOpen:h->key]) ++_cacheHits; else ++_cacheMisses; }
    return [self state:key cached:!_stateCacheOff];
}
- (BOOL)stateCacheEnabled { return !_stateCacheOff; }
- (void)setStateCacheEnabled:(BOOL)on { _stateCacheOff = !on; }
- (int)stateCacheHits { return _cacheHits; }
- (int)stateCacheMisses { return _cacheMisses; }
- (void)resetStateCacheCounters { _cacheHits = _cacheMisses = 0; }

- (BOOL)applyPluginStateXML:(NSString*)xml forPlugin:(NSString*)key {
    auto* h = [self held:key]; auto t = oprust::Rack::parse(rustJ(xml)); if (!h || !t.isValid()) return NO;
    _rack->apply(*h, t); if (h->group.isNotEmpty()) _rack->seed(*h);
    [self needDocument]; return YES;
}
- (BOOL)applyPluginStateXML:(NSString*)xml forPlugin:(NSString*)key forObjectID:(NSString*)uuid {
    if (auto* h = [self held:key]; h && h->owner != rustJ(uuid)) { ++_foreign; return NO; }
    return [self applyPluginStateXML:xml forPlugin:key];
}

- (NSArray<NSString*>*)pluginProgramNames:(NSString*)key {
    NSMutableArray* out = [NSMutableArray array]; auto* h = [self held:key]; if (!h || !h->p) return out;
    const int n = h->p->getNumPrograms(); if (n <= 1 && h->p->getProgramName(0).trim().isEmpty()) return out;
    for (int i = 0; i < n; ++i) { auto s = h->p->getProgramName(i); if (s.trim().isEmpty()) s = juce::String(i + 1); [out addObject:rustNS(s)]; }
    return out;
}
- (int)pluginCurrentProgram:(NSString*)key { auto* h = [self held:key]; return h && h->p ? h->p->getCurrentProgram() : -1; }
- (BOOL)setPluginProgram:(NSString*)key index:(int)i {
    auto* h = [self held:key]; if (!h || !h->p || i < 0 || i >= h->p->getNumPrograms()) return NO;
    h->p->setCurrentProgram(i); h->dirty.store(true); return YES;
}
- (BOOL)debugSetPluginProperty:(NSString*)property value:(double)v forPlugin:(NSString*)key {
    auto* h = [self held:key]; if (!h) return NO;
    h->tree.setProperty(juce::Identifier(rustJ(property)), v, nullptr); h->dirty.store(true); if (h->effect) oprust::Rack::lay(*h); [self needDocument]; return YES;
}
- (NSString*)pluginStateChunkBase64:(NSString*)key { auto* h = [self held:key]; if (!h || !h->p || h->internal) return nil; const auto m = h->chunk(); return [[NSData dataWithBytes:m.getData() length:m.getSize()] base64EncodedStringWithOptions:0]; }

// MARK: Channel width

- (BOOL)pluginCanSidechain:(NSString*)key {
    auto* h = [self held:key]; if (!h) return NO; if (h->internal) return h->identifier == "compressor" || h->identifier == "objKeyProbe";
    return h->p && (h->p->getTotalNumInputChannels() > 2 || h->p->getTotalNumInputChannels() > h->p->getTotalNumOutputChannels());
}
/// What a pair becomes around a one-input plugin, read in what PLAYS. In: a side or the sum (a cable's own choice before it leaves nothing
/// to do). Out: one channel given back on both.
static NSString* rustSide(int mode) { return @[ @"left", @"left", @"right", @"sum" ][(NSUInteger) std::clamp(mode, 0, 3)]; }
- (void)halvesOf:(const juce::String&)uid in:(NSDictionary**)in out:(NSDictionary**)out {
    auto h = _rack->find(uid); if (!_player->last || !h || !h->p || h->instrument || h->p->getMainBusNumInputChannels() != 1) return;
    for (auto& d : _player->last->plan.plugins) if (d.uid == uid) {
        if (!d.picked) *in = @{ @"active": @YES, @"mode": rustSide(d.fold) };
        if (h->p->getMainBusNumOutputChannels() <= 1) *out = @{ @"active": @YES, @"mode": rustSide(d.fold) };
    }
}
/// The chain of a host as the engine PLAYS it: what is off is not there, and neither are the fader and the window, which are not effects here.
- (NSArray<NSDictionary*>*)engineChainForObjectID:(NSString*)uuid {
    if (!_player->last || !uuid) return nil;
    auto& plan = _player->last->plan; const auto id = rustJ(uuid);
    const int node = plan.ids.count(id) ? plan.ids[id] : plan.stems.count(id) ? plan.stems[id] : -1; if (node < 0) return nil;
    const auto walk = [&](const auto& walk, const std::vector<oprust::FxDef>& list) -> NSArray* {
        NSMutableArray* all = [NSMutableArray array];
        auto add = [&](NSString* role, NSString* type, const juce::String& key, const void* at, NSDictionary* more) {
            NSMutableDictionary* e = [NSMutableDictionary dictionaryWithDictionary:@{ @"index": @(all.count), @"role": role, @"type": type, @"enabled": @YES, @"instance": [NSString stringWithFormat:@"%p", at] }];
            if (key.isNotEmpty()) e[@"key"] = rustNS(key);
            if (more) [e addEntriesFromDictionary:more];
            [all addObject:e]; };
        for (auto& f : list) switch (f.kind) {
            case OP_FX_PICK: add(f.uid.isEmpty() ? @"channel_mode" : @"pick", @"pick", f.uid, &f, @{ @"mode": rustSide(f.id) }); break;
            case OP_FX_RACK: { NSMutableArray* b = [NSMutableArray array]; for (auto& v : f.voices) [b addObject:walk(walk, v)]; add(@"parallel", @"rack", f.uid, &f, @{ @"branches": b }); break; }
            case OP_FX_MARK: add(@"send", @"mark", {}, &f, nil); break;
            case OP_FX_PLUGIN: case OP_FX_INSTRUMENT: for (int k : f.plugins) {
                auto& d = plan.plugins[(size_t) k]; auto h = _rack->find(d.uid); NSDictionary *in = nil, *out = nil; [self halvesOf:d.uid in:&in out:&out];
                if (in) add(@"fold_in", @"fold", {}, &d, @{ @"mode": in[@"mode"] });
                add(@"fx", rustNS(d.identifier), d.uid, h ? h->p.get() : nullptr, nil);
                if (out) add(@"fold_out", @"fold", {}, &d, @{ @"mode": out[@"mode"] });
            } break;
            default: if (f.uid.isEmpty()) add(@"gain", @"gain", {}, &f, nil); else { auto h = _rack->find(f.uid); add(@"fx", h ? rustNS(h->identifier) : @"", f.uid, h.get(), nil); }
        }
        return all; };
    return walk(walk, plan.fx[(size_t) node]);
}
/// Whether an effect is in what PLAYS: off, passive (under a host's instrument) or not laid yet, it is not.
- (BOOL)isPlayed:(const juce::String&)uid {
    if (!_player->last) return NO;
    auto& plan = _player->last->plan;
    if (std::any_of(plan.plugins.begin(), plan.plugins.end(), [&](auto& d) { return d.uid == uid; })) return YES;
    const auto in = [&](const auto& in, const std::vector<oprust::FxDef>& list) -> bool {
        for (auto& f : list) { if (f.uid == uid) return true; for (auto& v : f.voices) if (in(in, v)) return true; } return false; };
    for (auto& l : plan.fx) if (in(in, l)) return YES;
    return NO;
}
/// The tree of clips the engine PLAYS (@see OBJEngineCore debugEngineLayout).
- (NSArray<NSDictionary*>*)debugEngineLayout {
    NSMutableArray* out = [NSMutableArray array]; if (!_player->last) return out;
    auto& plan = _player->last->plan; const auto& nodes = plan.nodes;
    const auto nameOf = [&](int i) { return plan.names[(size_t) i].upToFirstOccurrenceOf("#", false, false); };
    for (int i = 0; i < (int) nodes.size(); ++i) {
        const auto name = nameOf(i); const bool notes = name.endsWith("/midi"); const auto key = notes ? name.dropLastCharacters(5) : name;
        const auto& n = nodes[(size_t) i];
        if (notes ? plan.ids.count(key) > 0 : plan.ids.count(key) == 0 || n.kind == OP_AUX) continue;      // the notes of a clip with its own instrument: said once, by the clip
        const auto up = n.parent < 0 ? juce::String() : nameOf(n.parent); const bool inGroup = plan.ids.count(up) > 0;
        const bool own = i + 1 < (int) nodes.size() && nameOf(i + 1) == name + "/midi";
        [out addObject:@{ @"id": rustNS(key), @"kind": notes || own ? @"midi" : n.kind == OP_GROUP ? @"container" : @"clip", @"parent": inGroup ? (id) rustNS(up) : (id) [NSNull null],
                          @"start": @(n.start), @"end": @(n.start + n.duration), @"track": @0 }];
    }
    return out;
}
/// The side of a stereo file, as played: 0 = the pair.
- (NSInteger)channelModeForID:(NSString*)uuid {
    if (!_player->last || !uuid) return 0;
    auto& plan = _player->last->plan; auto it = plan.ids.find(rustJ(uuid)); if (it == plan.ids.end()) return 0;
    for (auto& f : plan.fx[(size_t) it->second]) if (f.kind == OP_FX_PICK && f.uid.isEmpty()) return f.id;
    return 0;
}
- (NSDictionary<NSString*, id>*)pluginChannelInfo:(NSString*)key probeVariants:(BOOL)probe {
    auto* h = [self held:key]; if (!h) return nil;
    if (h->internal) return @{ @"external": @NO, @"loaded": @YES, @"inputs": @2, @"outputs": @2 };
    NSDictionary *foldIn = nil, *foldOut = nil; [self halvesOf:h->key in:&foldIn out:&foldOut];
    if (!h->p) return @{ @"external": @YES, @"loaded": @NO };
    const int in = h->p->getMainBusNumInputChannels(), out = h->p->getMainBusNumOutputChannels(); const char* cur = objWidthVariantID(in, out);
    NSMutableDictionary* d = [NSMutableDictionary dictionaryWithDictionary:@{ @"external": @YES, @"loaded": @YES, @"inputs": @(in), @"outputs": @(std::max(1, out)), @"format": rustNS(h->format), @"current": cur ? (id) @(cur) : (id) [NSNull null] }];
    if (foldIn) d[@"fold_in"] = foldIn; if (foldOut) d[@"fold_out"] = foldOut;
    if (!probe) return d;
    d[@"exact"] = @((BOOL) (h->format == "AudioUnit"));      // a prepared VST3 says yes to nearly everything: the change itself decides
    auto& seen = _widths[h->key]; if (seen.first != h->serial) { seen.first = h->serial; seen.second.clear(); }
    NSMutableArray* all = [NSMutableArray array];
    for (NSString* v in @[ @"mono", @"mono_stereo", @"stereo" ]) {
        int a = 0, b = 0; objWidthVariantCounts(v, a, b); const std::string id = v.UTF8String;
        if (!seen.second.count(id)) seen.second[id] = objLayoutForVariant(*h->p, a, b).has_value();
        [all addObject:@{ @"id": v, @"inputs": @(a), @"outputs": @(b), @"supported": @((BOOL) (seen.second[id] && !_refused.count(h->key + "|" + juce::String(id)))), @"current": @((BOOL) (a == in && b == out)) }];
    }
    d[@"variants"] = all; return d;
}
- (NSDictionary<NSString*, id>*)setChannelLayoutVariant:(NSString*)variant forPlugin:(NSString*)key forObjectID:(NSString*)uuid {
    auto fail = [](NSString* r) -> NSDictionary* { return @{ @"ok": @NO, @"reason": r }; };
    if (!key || !variant) return fail(@"bad_params");
    auto* h = [self held:key]; if (!h) return fail(@"unknown_plugin");
    if (uuid && h->owner != rustJ(uuid)) { ++_foreign; return fail(@"foreign_host"); }
    if (h->internal) return fail(@"not_external");
    int in = 0, out = 0; if (!objWidthVariantCounts(variant, in, out)) return fail(@"bad_variant");
    if (!h->p) return fail(@"not_loaded");
    auto is = [&] { return h->p && h->p->getMainBusNumInputChannels() == in && h->p->getMainBusNumOutputChannels() == out; };
    if (is()) return @{ @"ok": @YES, @"changed": @NO, @"inputs": @(in), @"outputs": @(out), @"current": variant };
    const auto refusal = h->key + "|" + rustJ(variant); const auto wanted = _refused.count(refusal) ? std::nullopt : objLayoutForVariant(*h->p, in, out);
    if (!wanted) return fail(@"unsupported");
    // A width is taken by a NEW instance, with the settings of this one, while this one goes on playing until the next document.
    oprust::Rack::read(*h); const auto before = h->tree.createCopy();
    h->tree.setProperty("layout", oprust::Rack::widths(*wanted), nullptr); _rack->reopen(*h);
    const bool ok = is(); if (!ok) { _refused.insert(refusal); h->tree = before; _rack->reopen(*h); }
    h->xml = {}; h->dirty.store(true); [self needDocument];
    return ok ? @{ @"ok": @YES, @"changed": @YES, @"inputs": @(in), @"outputs": @(out), @"current": variant } : fail(@"refused");
}
- (NSDictionary<NSString*, id>*)pluginBusesInfo:(NSString*)key {
    auto* h = [self held:key]; if (!h || h->owner.isEmpty()) return nil;
    auto buses = [&](bool in) -> id {
        if (!h->p) return [NSNull null];
        NSMutableArray* a = [NSMutableArray array];
        for (int i = 0; i < h->p->getBusCount(in); ++i) { auto* b = h->p->getBus(in, i);
            [a addObject:@{ @"index": @(i), @"name": rustNS(b->getName()), @"channels": @(b->getNumberOfChannels()), @"enabled": @((BOOL) b->isEnabled()), @"enabled_by_default": @((BOOL) b->isEnabledByDefault()), @"main": @((BOOL) b->isMain()), @"layout": rustNS(b->getCurrentLayout().getDescription()) }]; }
        return a;
    };
    NSMutableDictionary* d = [NSMutableDictionary dictionaryWithDictionary:@{ @"name": rustNS(h->name), @"type": h->internal ? rustNS(h->identifier) : @"vst", @"host": rustNS(h->owner), @"enabled": @([self isPlayed:h->key]), @"format": rustNS(h->format),
        @"can_sidechain": @([self pluginCanSidechain:key]), @"loaded": @((BOOL) (h->internal || h->p)), @"input_buses": buses(true), @"output_buses": buses(false) }];
    if (h->p) { d[@"total_input_channels"] = @(h->p->getTotalNumInputChannels()); d[@"total_output_channels"] = @(h->p->getTotalNumOutputChannels()); }
    return d;
}

// MARK: FX links

- (void)setPluginLinkGroup:(NSString*)key groupID:(NSString*)group { if (auto* h = [self held:key]; h && h->group != rustJ(group)) { h->group = rustJ(group); _rack->seed(*h); } }
- (void)clearPluginLinkGroup:(NSString*)key { if (auto* h = [self held:key]) h->group = {}; }
/// The member that carried the last change. Gone from the bin, one of those left speaks for it: they were given the same. None left (all of
/// them being rebuilt): it is still that one, which comes back under its key.
- (NSString*)linkGroupAuthority:(NSString*)group {
    const auto g = rustJ(group); auto it = _authority.find(g); if (it == _authority.end()) return nil;
    if (auto h = _rack->find(it->second); h && h->group == g) return rustNS(it->second);
    for (auto& [k, o] : _rack->all) if (o->group == g) return rustNS(k);
    return rustNS(it->second);
}
- (void)flushLinkedStateSync {
    std::vector<oprust::Rack::Ref> all; for (auto& [k, h] : _rack->all) if (h->group.isNotEmpty() && (h->hand.load() || h->watched || h->seen.getSize() > 0 || [self isEditorOpen:k])) all.push_back(h);
    for (auto& h : all) { if (_rack->follow(*h, [self drivenIn:h->key])) _authority[h->group] = h->key; [self spread:*h how:oprust::Rack::Flush]; }
}
- (NSArray<NSString*>*)resyncLinkedStateFrom:(NSString*)key { auto* h = [self held:key]; if (!h) return @[]; if (h->group.isNotEmpty()) _authority[h->group] = h->key; return [self spread:*h how:oprust::Rack::Force]; }
- (NSArray<NSString*>*)debugLinkStateTick:(NSString*)key force:(BOOL)force { auto* h = [self held:key]; return h && !h->internal ? [self spread:*h how:force ? oprust::Rack::Flush : oprust::Rack::Tick] : @[]; }
- (BOOL)isLinkStatePending:(NSString*)key { auto* h = [self held:key]; return h && h->group.isNotEmpty() && ((!h->p && !h->internal) || h->hand.load() || h->seen.getSize() > 0); }
- (void)relinkPluginAdoptingGroup:(NSString*)key groupID:(NSString*)group {
    auto* h = [self held:key]; if (!h) return; const auto g = rustJ(group); oprust::Rack::Ref donor;
    if (auto it = _authority.find(g); it != _authority.end() && it->second != h->key) if (auto o = _rack->find(it->second); o && o->group == g) donor = o;
    if (!donor) for (auto& [k, o] : _rack->all) if (o.get() != h && o->group == g && (o->p || o->internal)) { donor = o; break; }
    if (donor && donor->identifier == h->identifier) { auto t = oprust::Rack::parse(_rack->state(*donor, true, [self isEditorOpen:donor->key])); if (t.isValid()) _rack->apply(*h, t); }
    h->group = g; _rack->seed(*h); [self needDocument];
}

- (BOOL)debugInjectPluginStateChunk:(NSString*)base64 forPlugin:(NSString*)key {
    auto* h = [self held:key]; NSData* d = [[[NSData alloc] initWithBase64EncodedString:base64 options:0] autorelease]; if (!h || !h->p || d.length == 0) return NO;
    h->p->setStateInformation(d.bytes, (int) d.length); h->dirty.store(true); return YES;
}
- (BOOL)debugForcePluginProcessorChanged:(NSString*)key paramInfo:(BOOL)info {
    auto* h = [self held:key]; if (!h || !h->p) return NO;
    const auto own = h->chunk(); if (own.getSize() > 0) h->p->setStateInformation(own.getData(), (int) own.getSize());
    h->p->updateHostDisplay(juce::AudioProcessorListener::ChangeDetails{}.withProgramChanged(true).withParameterInfoChanged(info)); return YES;
}
- (NSDictionary*)linkStateDebugInfo {
    NSMutableDictionary *pushes = [NSMutableDictionary dictionary], *base = [NSMutableDictionary dictionary], *open = [NSMutableDictionary dictionary], *authority = [NSMutableDictionary dictionary];
    NSMutableArray *pending = [NSMutableArray array], *shaky = [NSMutableArray array]; NSUInteger total = 0; BOOL busy = NO;
    for (auto& [k, h] : _rack->all) {
        if (h->pushes > 0) { pushes[rustNS(k)] = @(h->pushes); total += (NSUInteger) h->pushes; }
        if (h->group.isEmpty()) continue;
        if (h->base.getSize() > 0) base[rustNS(k)] = @(h->base.getSize());
        if (h->hand.load()) open[rustNS(k)] = @1;
        if (h->hand.load() || h->seen.getSize() > 0 || (!h->p && !h->internal)) [pending addObject:rustNS(k)];
        busy |= h->hand.load() || [self isEditorOpen:k];
        if (h->shaky) [shaky addObject:rustNS(h->identifier)];
    }
    for (auto& [g, k] : _authority) authority[rustNS(g)] = rustNS(k);
    return @{ @"pushes_total": @(total), @"param_propagations": @(_rack->carried), @"param_refused": @0, @"authority": authority, @"pushes": pushes, @"baselines": base, @"gesture_open": open, @"pending": pending, @"unstable_types": shaky, @"timer_running": @(busy) };
}

// MARK: Native editors

- (void)openPluginEditor:(NSString*)key colorHex:(NSInteger)color {
    auto* h = [self held:key]; if (!h) return;
    if (auto it = _windows.find(h->key); it != _windows.end()) { it->second->setVisible(true); it->second->toFront(true); return; }
    [self restartIsolatedPlugin:key];
    _rack->open(*h, 3000); if (!h->p || !h->p->hasEditor()) return;
    if (h->away()) {
        const bool was = [self isEditorOpen:h->key]; [self openAway:*h colour:color]; if (!was && [self isEditorOpen:h->key]) { if (h->group.isNotEmpty()) _rack->seed(*h); if (_onEditorVisibilityChanged) _onEditorVisibilityChanged(key, YES); }
        return;
    }
    auto* editor = h->p->createEditorIfNeeded(); if (!editor) return;
    std::vector<juce::Component*> open; for (auto& [k, w] : _windows) open.push_back(w.get());
    __unsafe_unretained OBJEngineCore* me = self; const juce::String k = h->key;
    if (h->group.isNotEmpty()) _rack->seed(*h);
    _windows[k].reset(objMakePluginEditorWindow(k.toStdString(), h->p->getName(), editor, false, !_editorsSunk, color, open, [me, k] {
        // Closing destroys the window and this closure with it: everything it needs is taken first.
        OBJEngineCore* e = me; NSString* s = rustNS(k); [e closePluginEditor:s]; }));
    if (_onEditorVisibilityChanged) _onEditorVisibilityChanged(key, YES);
}
- (void)closePluginEditor:(NSString*)key {
    if (![self isEditorOpen:rustJ(key)]) return;
    NSString* k = [[key copy] autorelease]; [self flushLinkedStateSync];
    if (_awayWindows.count(rustJ(k))) { [self closeAway:rustJ(k) gone:NO]; if (_onEditorVisibilityChanged) _onEditorVisibilityChanged(k, NO); return; }
    auto it = _windows.find(rustJ(k)); if (it == _windows.end()) return;
    auto gone = std::move(it->second); _windows.erase(it); gone.reset();
    if (_onEditorVisibilityChanged) _onEditorVisibilityChanged(k, NO);
}
- (BOOL)isPluginEditorOpen:(NSString*)key { return [self isEditorOpen:rustJ(key)]; }
- (BOOL)pluginHasEditor:(NSString*)key { auto* h = [self held:key]; return h && h->p && h->p->hasEditor(); }
static NSWindow* rustWindow(juce::DocumentWindow& w) { void* v = w.getWindowHandle(); return v ? [(__bridge NSView*) v window] : nil; }
- (NSWindow*)pluginEditorNSWindow:(NSString*)key { auto it = _windows.find(rustJ(key)); return it == _windows.end() ? nil : rustWindow(*it->second); }
- (void)setPluginEditorsFloating:(BOOL)on { _editorsSunk = !on; for (auto& [k, w] : _windows) w->setAlwaysOnTop(on); for (auto& [k, a] : _awayWindows) { [self tellWindow:k what:on ? oprust::HostWindows::Float : oprust::HostWindows::Sink]; [self layPanel:a]; } }
- (NSArray<NSString*>*)visiblePluginEditorKeys { NSMutableArray* a = [NSMutableArray array]; for (auto& [k, w] : _windows) if (w->isVisible()) [a addObject:rustNS(k)]; for (auto& [k, w] : _awayWindows) if (w.visible) [a addObject:rustNS(k)]; return a; }
- (NSArray<NSString*>*)openPluginEditorKeys { NSMutableArray* a = [NSMutableArray array]; for (auto& [k, w] : _windows) [a addObject:rustNS(k)]; for (auto& [k, w] : _awayWindows) [a addObject:rustNS(k)]; return a; }
- (void)hidePluginEditors:(NSArray<NSString*>*)keys { for (NSString* k in keys) if (auto it = _windows.find(rustJ(k)); it != _windows.end()) it->second->setVisible(false); else [self showAway:rustJ(k) on:NO]; }
- (void)showPluginEditors:(NSArray<NSString*>*)keys { for (NSString* k in keys) if (auto it = _windows.find(rustJ(k)); it != _windows.end()) { it->second->setVisible(true); it->second->setAlwaysOnTop(!_editorsSunk); } else [self showAway:rustJ(k) on:YES]; }
- (BOOL)isEditingTextInPluginEditor { return !_windows.empty() && dynamic_cast<juce::TextEditor*>(juce::Component::getCurrentlyFocusedComponent()) != nullptr; }
- (BOOL)isPluginEditorWindowKey { NSWindow* key = [NSApp keyWindow]; if (key) for (auto& [k, w] : _windows) if (rustWindow(*w) == key) return YES; return NO; }
/// The editors leave with the app and come back with it (they float above the others' windows).
- (void)editorsFollowApp:(BOOL)active {
    if (_editorsAway == !active) return; _editorsAway = !active;
    if (active) { NSArray* back = [_leftWithApp autorelease]; _leftWithApp = nil; if (back) [self showPluginEditors:back]; }
    else { [_leftWithApp release]; _leftWithApp = [[self visiblePluginEditorKeys] retain]; [self hidePluginEditors:_leftWithApp]; }
}
/// The app is no longer in front: gone, unless what came forward is the window of an isolated plugin.
- (void)appLeft {
    if (!_sandbox) { [self editorsFollowApp:NO]; return; }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 150 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ [self editorsFollowApp:NSApp.isActive || [self isHostInFront]]; });
}
- (void)beginConsolidateEditParamWatch:(NSArray<NSString*>*)keys { _contentWatched.clear(); for (NSString* k in keys) _contentWatched.insert(rustJ(k)); for (auto& [k, h] : _rack->all) h->stirred.store(false); }
- (void)endConsolidateEditParamWatch { _contentWatched.clear(); }
- (void)beginPluginParamTouchWatch:(NSString*)key {
    auto* h = [self held:key]; if (!h) return; h->watched = true;
    if (!h->told) {
        __unsafe_unretained OBJEngineCore* me = self;
        auto relay = std::make_shared<objhand::Relay>([me, h](int event, int parameter) { if (me->_onPluginHand) me->_onPluginHand(rustNS(h->key), event, parameter); });      // its owner is `h`
        h->told = [relay](int event, int parameter) { relay->say(event, parameter); };
    }
    h->heard = true;
}
- (void)endPluginParamTouchWatch:(NSString*)key { if (auto* h = [self held:key]) { h->watched = false; h->heard = false; } }
- (BOOL)hearPluginValues:(NSString*)key {
    auto* h = [self held:key]; if (!h || !h->p) return NO;
    if (auto* r = h->away()) { if (h->format != "VST3" || !_sandbox->windows) return NO; [self tell:*r window:oprust::HostWindows::Hear with:{}]; } else if (!objhand::hear(*h->p)) return NO;
    h->dirty.store(true); return YES;
}
- (BOOL)debugPluginHand:(NSString*)action parameter:(NSInteger)parameter value:(float)value forPlugin:(NSString*)key {
    auto* h = [self held:key]; return h && h->p && objhand::play(*h->p, action, (int) parameter, value);
}
- (void)setPluginKeyFallback:(BOOL (^)(NSEvent*))b { objSetPluginKeyFallback(b); }
- (void)setPluginEditorAccessoryProvider:(NSView* (^)(NSString*))b { objSetPluginEditorAccessoryProvider(b); }
- (void)setPluginEditorTitleAccessoryProvider:(NSView* (^)(NSString*))b { objSetPluginEditorTitleAccessoryProvider(b); }
- (void)setPluginEditorLockViewProvider:(NSView* (^)(NSString*))b { objSetPluginEditorLockViewProvider(b); }
- (void)setPluginEditorPlacementProvider:(BOOL (^)(NSString*, NSSize, NSPoint*))b { objSetPluginEditorPlacementProvider(b); }
- (void)setPluginEditorFrameRecorder:(void (^)(NSString*, NSRect))b { objSetPluginEditorFrameRecorder(b); }
