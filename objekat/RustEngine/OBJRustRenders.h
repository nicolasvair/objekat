//
//  OBJRustRenders.h
//  Included INSIDE the @implementation of OBJRustEngine.mm: what is written to a file. Each render is a session of its
//  own (tools/moteur-rust-proto/bounce.h) made from a frozen copy, never from what plays: playback goes on.
//

// MARK: The frozen copy (main thread)

- (std::shared_ptr<OBJRustFrozen>)freeze:(std::vector<std::pair<double, double>>)ranges { return [self freeze:std::move(ranges) object:nil neutral:NO]; }
- (std::shared_ptr<OBJRustFrozen>)freeze:(std::vector<std::pair<double, double>>)ranges object:(NSString* _Nullable)object neutral:(BOOL)neutral {
    if (!_onPhotograph) return nullptr;
    NSString* folder = nil; NSData* (^doc)(void) = _onPhotograph(object, neutral, &folder); if (!doc) return nullptr;
    auto f = std::make_shared<OBJRustFrozen>(); f->document = [doc copy]; f->folder = juce::File(rustJ(folder)); f->ranges = std::move(ranges);
    for (auto& [k, h] : _rack->all) f->states[k] = _rack->state(*h, true, [self isEditorOpen:h->key]);
    return f;
}
- (NSString* _Nullable)freezeExportSnapshotForRanges:(NSArray<NSArray<NSNumber*>*>*)ranges {
    std::vector<std::pair<double, double>> rs;
    for (NSArray<NSNumber*>* r in ranges) { if (r.count < 2 || !(r[1].doubleValue > r[0].doubleValue)) return nil; rs.emplace_back(r[0].doubleValue, r[1].doubleValue); }
    auto f = rs.empty() ? nullptr : [self freeze:std::move(rs)]; if (!f) return nil;
    NSString* key = [[NSUUID UUID] UUIDString]; _frozen[key.UTF8String] = std::move(f); return key;
}
- (void)releaseExportSnapshot:(NSString*)s { if (s) _frozen.erase(s.UTF8String); }
- (void)releaseAllExportSnapshots { _frozen.clear(); }
- (NSInteger)exportSnapshotCount { return (NSInteger) _frozen.size(); }

// MARK: One render, start to finish

/// A render hears nothing live: « tout sauf le monitoring » isolates everything there.
- (BOOL)isolatesRendered:(const oprust::PluginDef&)d { return !d.ara && (_isolation == 1 || _isolation == 2 || (_isolation == 3 && _isolated.count(d.identifier) > 0)); }
- (std::string)renderFell:(const juce::String&)name { return ("Le plugin « " + name + " » s'est arrêté pendant le rendu : aucun fichier n'est écrit.").toStdString(); }

/// Reading and rendering happen on a thread of the render's own; the plugins open and close on the main one, one per
/// turn of the run loop. `end` is called there, once, after the last instance has gone.
- (void)render:(std::shared_ptr<OBJRustRender>)r then:(void (^)(void))end {
    end = [[end copy] autorelease];
    [NSThread detachNewThreadWithBlock:^{ @autoreleasepool {
        [NSThread currentThread].qualityOfService = NSQualityOfServiceUserInitiated;
        if (![self renderOnItsThread:*r] && r->error.empty()) r->error = "Cancelled";
        if (r->cancelled) r->error = "Cancelled";
        __block bool more = r->bounce != nullptr;
        while (more) dispatch_sync(dispatch_get_main_queue(), ^{ more = r->bounce->close(); });
        dispatch_async(dispatch_get_main_queue(), ^{ r->bounce.reset(); end(); });
    } }];
}
- (BOOL)renderOnItsThread:(OBJRustRender&)job {
    auto* r = &job; const double t0 = juce::Time::getMillisecondCounterHiRes();
    std::map<juce::String, juce::XmlElement> states;
    for (auto& [k, x] : r->what->states) if (auto e = juce::parseXML(x)) states.emplace(k, *e);
    NSData* json = r->what->document(); if (!json) { r->error = "Copie du projet impossible."; return NO; }
    // Fewer threads while another render runs beside it; what plays keeps its real-time ones anyway.
    r->bounce = std::make_unique<oprust::Bounce>(r->sr, std::max(1, std::min(6, (int) [NSProcessInfo processInfo].activeProcessorCount - 2)), _formats);
    auto* b = r->bounce.get();
    {
        std::lock_guard<std::mutex> g(_reading);
        std::shared_ptr<Player> p; { std::lock_guard<std::mutex> h(_playerLock); p = _player; }
        if (p) { [self forgetStale:*p]; b->x.sounds = p->x.sounds; }                                  // already in memory
        if (!b->read(juce::JSON::parse(juce::String::fromUTF8((const char*) json.bytes, (int) json.length)), r->what->folder, states)) { r->error = "Copie du projet impossible."; return NO; }
    }
    for (int k = 0; k < b->plugins(); ++k) { if (r->cancelled) return NO; dispatch_sync(dispatch_get_main_queue(), ^{
        auto h = _rack->find(b->doc->plan.plugins[(size_t) k].uid); const bool off = h && ([self isolatedError:*h] || h->stopped);
        b->open(k, *_rack, off, _sandbox && [self isolatesRendered:b->doc->plan.plugins[(size_t) k]]); }); }
    // Those that open in another process, all at once.
    for (const double since = juce::Time::getMillisecondCounterHiRes(); !b->coming.empty();) {
        if (r->cancelled) return NO; __block juce::String bad; dispatch_sync(dispatch_get_main_queue(), ^{ b->arrived(*_rack, bad); });
        if (bad.isEmpty() && juce::Time::getMillisecondCounterHiRes() - since > oprust::Bounce::kPatienceMs) bad = b->waited();
        if (bad.isNotEmpty()) { r->error = [self renderFell:bad]; return NO; }
        if (!b->coming.empty()) juce::Thread::sleep(5);
    }
    if (b->plugins() > 0) for (int k = 0; k < 30 && !r->cancelled; ++k) juce::Thread::sleep(10);                          // some finish taking their state on the main thread's next turns
    // Melodyne reads the frozen archive, or listens to the file again: nothing is rendered before it is done.
    for (__block bool busy = true; busy;) { if (r->cancelled) return NO; dispatch_sync(dispatch_get_main_queue(), ^{ busy = b->analysing(); }); if (busy) juce::Thread::sleep(50); }
    dispatch_sync(dispatch_get_main_queue(), ^{ b->fit(); });
    const double t1 = juce::Time::getMillisecondCounterHiRes();

    const int64_t from = std::llround(r->from * r->sr), total = std::llround((r->to - r->from) * r->sr);
    const bool flac = objIsFlacDestination(r->file); const int bits = flac ? objFlacBitDepth(r->bits) : r->bits;
    if (!objClearRenderDestination(r->file)) { r->error = "Le fichier de destination existe et ne peut pas être remplacé."; return NO; }
    r->file.getParentDirectory().createDirectory();
    std::unique_ptr<juce::OutputStream> stream = r->file.createOutputStream();
    const auto options = juce::AudioFormatWriterOptions{}.withSampleRate(r->sr).withNumChannels(2).withBitsPerSample(bits)
        .withMetadataValues(flac ? std::unordered_map<juce::String, juce::String>{} : [&] { std::unordered_map<juce::String, juce::String> m; const auto all = juce::WavAudioFormat::createBWAVMetadata({}, "created by objekat", {}, juce::Time::getCurrentTime(), from, {}); for (auto& k : all.getAllKeys()) m[k] = all[k]; return m; }());
    std::unique_ptr<juce::AudioFormatWriter> w; if (stream) { if (flac) w = juce::FlacAudioFormat().createWriterFor(stream, options); else w = OBJWavAudioFormat().createWriterFor(stream, options); }
    if (!w) { r->error = "Le moteur n'a pas pu préparer le rendu."; return NO; }
    if (r->tap) r->tap->reset(2, r->sr, total);
    // Tracktion Engine's dither (GPLv3, see NOTICE): shaped noise, one step wide; an exact silence stays one.
    struct Dither { float amp, off, s1 = 0, s2 = 0; juce::Random rnd; float was = 0;
        void run(float* x, int n) { for (int i = 0; i < n; ++i) { const float now = rnd.nextFloat(), d = off + amp * (now - was); was = now; float in = x[i]; const bool real = std::abs(in) > 0.000001f; in += 0.5f * (s1 + s1 - s2); const float out = in + d; if (real) x[i] = out; s2 = s1; s1 = in - out; } } };
    const float step = 1.0f / std::pow(2.0f, (float) (bits - 1)); Dither d[2] = { { step, step * 0.5f }, { step, step * 0.5f } };
    // A bake lets its chain ring past the end, as long as its plugins say, and stops at the first silence (-70 dB).
    int64_t last = total; if (r->ring) last += std::llround(b->tail() * r->sr);
    bool wrote = true, silent = false; int64_t heard = 0;
    const bool whole = b->run(from, last, [&](int64_t at, float* const* ch, int n) {
        if (at >= total) { float m = 0; for (int c = 0; c < 2; ++c) m = std::max(m, juce::AudioBuffer<float>(ch, 2, n).getMagnitude(c, 0, n)); if (m <= 0.00031622776f) { silent = true; return false; } }
        if (flac) for (int c = 0; c < 2; ++c) r->peak = std::max(r->peak.load(), juce::AudioBuffer<float>(ch, 2, n).getMagnitude(c, 0, n));
        if (r->dither && bits < 32) for (int c = 0; c < 2; ++c) d[c].run(ch[c], n);
        r->progress = (float) ((double) (at + n) / (double) std::max<int64_t>(1, total));
        const juce::AudioBuffer<float> view(ch, 2, n); if (r->tap) r->tap->addBlock(at, view, 0, n);
        wrote = w->writeFromAudioSampleBuffer(view, 0, n);
        // A WAV can be listened to while it grows: its header is brought up to date every six seconds of audio.
        if (!flac && at + n >= heard + std::llround(6 * r->sr)) { heard = at + n; w->flush(); }
        return wrote && !r->cancelled.load() && b->fell().isEmpty(); });
    if (const auto bad = b->fell(); bad.isNotEmpty() && r->error.empty() && !r->cancelled.load()) { wrote = false; r->error = [self renderFell:bad]; }
    if (!wrote && r->error.empty()) r->error = "Écriture impossible (disque plein ?).";
    // A hole in a file is worse than no file: the disk refused part of a sound.
    if (b->unread && r->error.empty() && !r->cancelled.load()) { wrote = false; r->error = "Un fichier son n'a pas pu être lu jusqu'au bout (disque débranché ?)."; }
    w.reset();
    NSLog(@"[PERF] rendu Rust : %d plugins, préparé en %.0f ms, %.1f s de son en %.0f ms", b->plugins(), t1 - t0, r->to - r->from, juce::Time::getMillisecondCounterHiRes() - t1);
    return (whole || silent) && wrote;
}

// MARK: The mix. `onEditCopy` NO (render the live project) changes nothing here: a render always has its own copy.

- (void)exportMixToFileAsync:(NSString*)f start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits dithering:(BOOL)d onEditCopy:(BOOL)c completion:(void (^)(BOOL, NSString*))done {
    if (!(b > a)) { if (done) done(NO, @"La sélection temporelle est vide."); return; }
    if (_export) { if (done) done(NO, @"Un export est déjà en cours."); return; }
    [self exportFrozen:[self freeze:{ { a, b } }] to:f start:a end:b sampleRate:sr bitDepth:bits dithering:d completion:done];
}
- (void)exportMixToFileAsync:(NSString*)f fromSnapshot:(NSString*)s rangeIndex:(NSInteger)i start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits dithering:(BOOL)d completion:(void (^)(BOOL, NSString*))done {
    if (_export) { if (done) done(NO, @"Un export est déjà en cours."); return; }
    if (!(b > a)) { if (done) done(NO, @"La sélection temporelle est vide."); return; }
    auto it = s ? _frozen.find(s.UTF8String) : _frozen.end();
    if (it == _frozen.end()) { if (done) done(NO, @"Copie figée du projet introuvable."); return; }
    if (i < 0 || (size_t) i >= it->second->ranges.size()) { if (done) done(NO, @"Plage inconnue dans la copie figée."); return; }
    [self exportFrozen:it->second to:f start:a end:b sampleRate:sr bitDepth:bits dithering:d completion:done];
}
- (void)exportFrozen:(std::shared_ptr<OBJRustFrozen>)what to:(NSString*)f start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits dithering:(BOOL)d completion:(void (^)(BOOL, NSString*))done {
    if (!what) { if (done) done(NO, @"Copie du projet impossible."); return; }
    auto r = std::make_shared<OBJRustRender>(); r->what = std::move(what); r->tap = std::make_shared<OBJExportTap>(); r->done = [done copy];
    r->file = juce::File(rustJ(f)); r->from = a; r->to = b; r->sr = sr > 0 ? sr : _player->sr; r->bits = (int) bits; r->dither = d;
    _export = r; _exportTap = r->tap;
    [self render:r then:^{ _export.reset(); if (r->done) r->done(r->error.empty(), r->error.empty() ? nil : [NSString stringWithUTF8String:r->error.c_str()]); }];
}
- (float)exportProgress { return _export ? juce::jlimit(0.0f, 1.0f, _export->progress.load()) : 0; }
- (BOOL)isExporting { return _export != nullptr; }
- (void)cancelExport { if (_export) _export->cancelled = true; }
- (NSData*)exportPeaks { return _exportTap ? _exportTap->peaks() : nil; }
- (NSData*)exportLoudnessBlocksFrom:(NSInteger)from { return _exportTap ? _exportTap->loudnessFrom(from) : nil; }

// MARK: One object

- (void)renderObject:(NSString*)object to:(NSString*)f start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(int)bits neutral:(BOOL)neutral completion:(void (^)(BOOL))done {
    auto what = b > a ? [self freeze:{ { a, b } } object:object neutral:neutral] : nullptr;
    if (!what) { NSLog(@"[RUST] rendu de %@ impossible : objet inconnu ou plage vide", object); if (done) done(NO); return; }
    done = [[done copy] autorelease];
    auto r = std::make_shared<OBJRustRender>(); r->what = std::move(what); r->ring = neutral;
    r->file = juce::File(rustJ(f)); r->from = a; r->to = b; r->sr = sr > 0 ? sr : _player->sr; r->bits = bits;
    const std::string key(object.UTF8String), path(f.UTF8String); _objectRenders.emplace(key, r);
    [self render:r then:^{
        for (auto it = _objectRenders.begin(); it != _objectRenders.end(); ++it) if (it->second == r) { _objectRenders.erase(it); break; }
        if (objIsFlacDestination(r->file) && r->error.empty()) _renderPeaks[path] = r->peak;
        if (!r->error.empty()) { NSLog(@"[RUST] rendu de %@ : %s", object, r->error.c_str()); r->file.deleteFile(); }
        if (done) done(r->error.empty()); }];
}
- (void)renderGroupToFileAsync:(NSString*)g filePath:(NSString*)f start:(double)a end:(double)b completion:(void (^)(BOOL))done { [self renderObject:g to:f start:a end:b sampleRate:0 bitDepth:32 neutral:YES completion:done]; }
- (void)renderClipToFileAsync:(NSString*)c filePath:(NSString*)f start:(double)a end:(double)b completion:(void (^)(BOOL))done { [self renderObject:c to:f start:a end:b sampleRate:0 bitDepth:32 neutral:YES completion:done]; }
- (void)renderObjectAloneToFileAsync:(NSString*)o filePath:(NSString*)f start:(double)a end:(double)b sampleRate:(double)sr bitDepth:(NSInteger)bits completion:(void (^)(BOOL))done { [self renderObject:o to:f start:a end:b sampleRate:sr bitDepth:(int) bits neutral:NO completion:done]; }
/// `faders` says what the document already says: the model's values, never a listening state.
- (void)renderConsolidateContentToFileAsync:(NSString*)o filePath:(NSString*)f start:(double)a end:(double)b faders:(NSArray<NSDictionary*>*)faders completion:(void (^)(BOOL))done { [self renderObject:o to:f start:a end:b sampleRate:0 bitDepth:32 neutral:NO completion:done]; }
- (float)renderProgressForObject:(NSString*)o {
    auto it = o ? _objectRenders.find(o.UTF8String) : _objectRenders.end();
    return it == _objectRenders.end() ? -1 : juce::jlimit(0.0f, 1.0f, it->second->progress.load());
}
- (void)cancelRenderForObject:(NSString*)o {
    if (o) for (auto [it, end] = _objectRenders.equal_range(o.UTF8String); it != end; ++it) it->second->cancelled = true;
}
- (NSNumber*)takeRenderPeakForFilePath:(NSString*)f {
    auto it = f ? _renderPeaks.find(f.UTF8String) : _renderPeaks.end(); if (it == _renderPeaks.end()) return nil;
    NSNumber* n = @(it->second); _renderPeaks.erase(it); return n;
}
