//
//  OBJRustAra.h
//  Included INSIDE the @implementation of OBJRustEngine.mm: the ARA sources (Melodyne) seen from the app. Main thread.
//  The instances, their documents and their archives live in tools/moteur-rust-proto/ara.h; what is heard follows the
//  document (its `araSource`), which borrows them. Same answers and same words as OBJEngineCore.
//

static juce::String araKey(NSString* uuid) { return rustJ(uuid) + "/ara"; }

// MARK: What a source has to know of its clip: the calls that make one, since it is asked for before any document

- (void)addSoundObject:(OBJSoundObjectData*)d withID:(NSString*)uuid { _clips[rustJ(uuid)] = { rustJ(d.filePath), d.startTime, d.duration, d.sourceOffset }; }
- (void)updatePosition:(double)a duration:(double)d sourceOffset:(double)o loopEnabled:(BOOL)loop loopRangeStart:(double)ls loopRangeEnd:(double)le forID:(NSString*)uuid {
    auto it = _clips.find(rustJ(uuid)); if (it == _clips.end()) return; auto& c = it->second; c.start = a; c.duration = d; c.offset = o; c.loop = loop; }
- (void)updateSpeedRatio:(double)r forID:(NSString*)uuid { if (auto it = _clips.find(rustJ(uuid)); it != _clips.end()) it->second.speed = r; }
- (void)updateIsReversed:(BOOL)r forID:(NSString*)uuid { if (auto it = _clips.find(rustJ(uuid)); it != _clips.end()) it->second.reversed = r; }
- (void)splitClip:(const juce::String&)a at:(double)t to:(const juce::String&)b {
    auto it = _clips.find(a); if (it == _clips.end()) return; auto c = it->second; const double cut = t - c.start; it->second.duration = cut; c.start = t; c.offset += cut * c.speed; c.duration -= cut; _clips[b] = c; }
/// The object leaves the engine: its source with it.
- (void)forgetClip:(NSString*)uuid { _clips.erase(rustJ(uuid)); if (_bay->find(araKey(uuid))) [self removeARASourceForObjectID:uuid]; }

// MARK: Laying and lifting

- (NSDictionary*)resolveARAPluginInfo:(NSDictionary*)info { return [self resolveARAPluginInfo:info definitive:nullptr]; }
- (NSDictionary*)resolveARAPluginInfo:(NSDictionary*)info definitive:(BOOL*)definitive {
    if (definitive) *definitive = NO; if (!info[@"format"] || !info[@"identifier"]) return nil;
    if (![info[@"format"] isEqual:@"VST3"]) { if (definitive) *definitive = YES; return nil; }
    bool sure = false; const auto* d = oprust::Bay::resolve(_formats, rustJ(info[@"identifier"]), rustJ(info[@"name"]), sure); if (definitive) *definitive = sure;
    return d ? @{ @"identifier": info[@"identifier"], @"format": @"VST3", @"name": rustNS(d->name), @"manufacturer": rustNS(d->manufacturerName) } : nil;
}
- (NSString*)setARASource:(NSDictionary*)info archive:(NSDictionary*)archive forObjectID:(NSString*)uuid {
    auto it = _clips.find(rustJ(uuid)); if (it == _clips.end()) return @"not_an_audio_clip"; const auto& c = it->second; const auto key = araKey(uuid);
    if (auto s = _bay->find(key); s && s->at.file == c.file) return @"already_ara";
    if (!juce::File::isAbsolutePath(c.file) || !juce::File(c.file).existsAsFile()) return @"source_file_missing";
    if (std::abs(c.speed - 1.0) > 1.0e-9) return @"speed_not_one"; if (c.reversed) return @"reversed"; if (c.loop) return @"looping";
    if (![info[@"format"] isEqual:@"VST3"]) return @"not_ara_plugin";
    if (_bay->find(key)) [self closeARAEditorForObjectID:uuid];
    const double t0 = juce::Time::getMillisecondCounterHiRes(); _bay->time = { _tempo, (int) _num, (int) _den };
    const auto no = _bay->set(key, { c.file, rustJ(info[@"identifier"]), rustJ(info[@"name"]), c.start, c.duration, c.offset, rustJ(archive[@"data"]), rustJ(archive[@"sourceID"]), rustJ(archive[@"modID"]), rustJ(archive[@"docArchiveID"]) });
    if (no.isNotEmpty()) { NSLog(@"[ARA] setARASource: échec pour %@", uuid); return rustNS(no); }
    NSLog(@"[PERF] ara setARASource: %.0f ms, instances=%d (%@)", juce::Time::getMillisecondCounterHiRes() - t0, (int) _bay->all.size(), info[@"name"]);
    if (_bay->missed.erase(key) > 0) [self needDocument];                 // a document came by before it
    return nil;
}
- (void)removeARASourceForObjectID:(NSString*)uuid { [self closeARAEditorForObjectID:uuid]; _bay->drop(araKey(uuid)); }
- (void)tendARA {
    if (_bay->docs.empty()) return; _bay->time = { _tempo, (int) _num, (int) _den }; __unsafe_unretained OBJEngineCore* me = self;
    _bay->tick([me](const juce::String& k) { if (me->_onARAContentChanged) me->_onARAContentChanged(rustNS(k.upToLastOccurrenceOf("/", false, false))); },
               [me](int kind, double a, double b) { if (me->_onARATransportRequest) me->_onARATransportRequest(kind, a, b); });
}

// MARK: Archives, state, notes

- (NSDictionary*)captureARAArchiveForObjectID:(NSString*)uuid {
    auto s = _bay->find(araKey(uuid)); if (!s) return nil; const double t0 = juce::Time::getMillisecondCounterHiRes();
    const auto m = oprust::Bay::capture(*s); const double ms = juce::Time::getMillisecondCounterHiRes() - t0; if (m.getSize() == 0) return nil;
    NSLog(@"[PERF] ara capture: %.1f ms, %zu octets", ms, m.getSize());
    return @{ @"data": rustNS(m.toBase64Encoding()), @"sourceID": rustNS(s->file->id), @"modID": rustNS(s->modID), @"docArchiveID": rustNS(juce::String::fromUTF8(s->doc->factory.get()->documentArchiveID)), @"bytes": @((long long) m.getSize()), @"ms": @(ms) };
}
- (BOOL)isARAArchiveStaleForObjectID:(NSString*)uuid { auto s = _bay->find(araKey(uuid)); return s && s->stale; }
#if DEBUG
- (void)debugMarkARAStale:(NSArray<NSString*>*)ids { for (NSString* uuid in ids) if (auto s = _bay->find(araKey(uuid))) { s->stale = true; if (_onARAContentChanged) _onARAContentChanged(uuid); } }
#endif
- (NSDictionary*)araStatusForObjectID:(NSString*)uuid {
    auto s = _bay->find(araKey(uuid)); const bool clip = _clips.count(rustJ(uuid)) > 0;
    if (!s) return @{ @"valid": @NO, @"analysing": @NO, @"regions": @0, @"mode": clip ? @"disabled" : @"none", @"plugin": @"" };
    return @{ @"valid": @YES, @"analysing": @((BOOL) oprust::Bay::analysing(*s)), @"regions": @1, @"mode": @"ara", @"plugin": rustNS(s->name) };
}
- (NSDictionary*)debugARATempoForObjectID:(NSString*)uuid {
    auto s = _bay->find(araKey(uuid)); if (!s || !s->music) return nil; auto& m = *s->music; const int reads = m.reads; oprust::AraContent c; NSMutableArray *tempo = [NSMutableArray array], *bars = [NSMutableArray array];
    auto each = [&](ARA::ARAContentType k, auto take) { auto h = c.createMusicalContextContentReader(oprust::araRef<oprust::AraMusic, ARA::ARAMusicalContextHostRef>(&m), k, nullptr); for (int i = 0; i < c.getContentReaderEventCount(h); ++i) take(c.getContentReaderDataForEvent(h, i)); c.destroyContentReader(h); };
    each(ARA::kARAContentTypeTempoEntries, [&](const void* p) { auto* e = (const ARA::ARAContentTempoEntry*) p; [tempo addObject:@[ @(e->timePosition), @(e->quarterPosition) ]]; });
    each(ARA::kARAContentTypeBarSignatures, [&](const void* p) { auto* e = (const ARA::ARAContentBarSignature*) p; [bars addObject:@[ @(e->position), @(e->numerator), @(e->denominator) ]]; });
    m.reads = reads; return @{ @"tempo": tempo, @"bars": bars, @"reads": @(reads), @"context": @((long long) (intptr_t) &m) };
}
- (NSArray<NSDictionary*>*)araAnalysedNotesForObjectID:(NSString*)uuid {
    NSMutableArray* out = [NSMutableArray array]; auto s = _bay->find(araKey(uuid)); if (!s) return out;
    for (auto& n : oprust::Bay::notes(*s)) [out addObject:@{ @"pitch": @(n.pitch), @"start": @(n.start), @"duration": @(n.duration), @"velocity": @((int) juce::MidiMessage::floatValueToMidiByte(juce::jlimit(0.0f, 1.0f, n.level))) }];
    return out;
}
- (NSDictionary*)debugARAProbe:(NSDictionary*)info {
    NSMutableDictionary* out = [NSMutableDictionary dictionary]; NSDictionary* r = [self resolveARAPluginInfo:info]; out[@"has_ara"] = @(r != nil); if (!r) return out;
    out[@"resolved_identifier"] = r[@"identifier"]; out[@"resolved_format"] = r[@"format"]; out[@"resolved_name"] = r[@"name"];
    bool sure = false; const auto* d = oprust::Bay::resolve(_formats, rustJ(r[@"identifier"]), rustJ(r[@"name"]), sure); if (!d) return out;
    const auto& made = oprust::Bay::factory(_formats, *d); const auto* f = made.araFactory.get();
    if (!f) { out[@"factory_error"] = made.errorMessage.isEmpty() ? @"no ARA factory" : rustNS(made.errorMessage); return out; }
    out[@"factory_archive_id"] = f->documentArchiveID ? [NSString stringWithUTF8String:f->documentArchiveID] : @""; out[@"factory_plugin_name"] = f->plugInName ? [NSString stringWithUTF8String:f->plugInName] : @"";
    out[@"api_generation_lowest"] = @((int) f->lowestSupportedApiGeneration); out[@"api_generation_highest"] = @((int) f->highestSupportedApiGeneration);
    out[@"supports_timestretch"] = @((f->supportedPlaybackTransformationFlags & ARA::kARAPlaybackTransformationTimestretch) != 0); return out;
}

// MARK: The editor. A window like the others', under the source's own key.

- (void)openARAEditorForObjectID:(NSString*)uuid sourceKey:(NSString*)sourceKey colorHex:(NSInteger)color {
    auto s = _bay->find(araKey(uuid)); if (!s || sourceKey.length == 0) return; const auto k = rustJ(sourceKey);
    if (auto it = _windows.find(k); it != _windows.end()) { it->second->setVisible(true); it->second->toFront(true); return; }
    auto* editor = s->p->hasEditor() ? s->p->createEditorIfNeeded() : nullptr; if (!editor) return;
    std::vector<juce::Component*> open; for (auto& [o, w] : _windows) open.push_back(w.get());
    __unsafe_unretained OBJEngineCore* me = self; _araEditors[rustJ(uuid)] = k;
    _windows[k].reset(objMakePluginEditorWindow(k.toStdString(), s->name, editor, true, !_editorsSunk, color, open, [me, k] { OBJEngineCore* e = me; NSString* n = rustNS(k); [e closePluginEditor:n]; }));
    if (_onEditorVisibilityChanged) _onEditorVisibilityChanged(sourceKey, YES);
    [self notifyARASelection:@[ uuid ]];
}
- (void)closeARAEditorForObjectID:(NSString*)uuid { auto it = _araEditors.find(rustJ(uuid)); if (it == _araEditors.end()) return; const auto k = it->second; _araEditors.erase(it); [self closePluginEditor:rustNS(k)]; }
- (void)notifyARASelection:(NSArray<NSString*>*)ids {
    if (_araEditors.empty()) return; std::map<oprust::AraDoc*, std::pair<std::vector<ARA::ARAPlaybackRegionRef>, std::vector<ARA::ARARegionSequenceRef>>> by;
    for (NSString* uuid in ids) if (auto s = _bay->find(araKey(uuid))) { by[s->doc.get()].first.push_back(s->region->getPluginRef()); by[s->doc.get()].second.push_back(s->seq->getPluginRef()); }
    for (auto& [uuid, k] : _araEditors) if (auto s = _bay->find(uuid + "/ara"); s && _windows.count(k)) if (auto it = by.find(s->doc.get()); it != by.end()) {
        ARA::ARAViewSelection v = juce::makeARASizedStruct(&ARA::ARAViewSelection::timeRange); v.playbackRegionRefs = it->second.first.data(); v.playbackRegionRefsCount = it->second.first.size(); v.regionSequenceRefs = it->second.second.data(); v.regionSequenceRefsCount = it->second.second.size();
        if (const auto* x = oprust::araInstance(s->ext); x && x->editorViewInterface) x->editorViewInterface->notifySelection(x->editorViewRef, &v);
    }
}
