// Un plugin dans un autre processus, vu d'ici comme une instance ordinaire. Inclus par host.cpp.
//   op-proto pluginhost --shm=NOM --fd=N ...     (lancé par `Hosts` ; dans l'app, le même binaire, @see main.swift)
//
// Le bloc passe par une VOIE en mémoire partagée : un fil qui appelle en prend une, le fil de l'hôte qui la sert répond, sans latence ajoutée.
// Le reste (ouvrir, état, réglages touchés, fenêtre) passe par une paire de prises, jamais par le fil audio, et jamais en faisant attendre sans limite.
// Un hôte qui meurt ne rend muets que ses plugins ; le surveillant le relance, états compris, sans que le fil principal s'en occupe.
#pragma once

constexpr int kLanes = 40, kSets = 512, kInst = 4096;
struct alignas (64) Lane {
    alignas (64) std::atomic<uint32_t> req { 0 };
    alignas (64) std::atomic<uint32_t> done { 0 };
    struct Set { int32_t index; float v; };
    alignas (64) uint64_t in = 0, out = 0; int32_t id = -1, chans = 0, n = 0, numMidi = 0, numSets = 0, num = 4, den = 4; Head head; double bpm = 120;
    Set sets[kSets]; OPMidi midi[OP_POST]; float audio[kMaxChannels][kMaxLen];
};
struct PlugRegion { std::atomic<int32_t> quit { 0 }, culprit { -1 }, victim { -1 }, how { 0 };      // victim, how : les pannes du banc, à l'appel près
    std::atomic<double> periodMs { 0 };      // l'échéance promise au système ; elle change avec la carte
    Lane lanes[kLanes]; };

// Vers l'hôte ; celles qui ont une réponse la reçoivent par kReply.
enum : int32_t { kOpen = 1, kClose, kSetState, kTouch, kEditor, kSet, kGetState, kProgram, kPrepare, kReset, kProbe, kText, kWindow, kFault, kReply = 100, kTouched, kDirty, kValues, kLatency, kGesture, kChanged, kWindowIs, kKey, kGone };
struct Msg { int32_t op = 0, id = 0, seq = 0, a = 0; float v = 0; uint32_t size = 0; };
struct Info { int32_t ok = 0, ins = 0, outs = 0, mainIn = 0, mainOut = 0, latency = 0, params = 0; double tail = 0; char name[128] = {}, err[256] = {}; };
static bool readAll (int fd, void* p, size_t n) { for (auto* c = (char*) p; n > 0;) { const auto k = ::read (fd, c, n); if (k < 0 && errno == EINTR) continue; if (k <= 0) return false; c += k; n -= (size_t) k; } return true; }
static bool writeAll (int fd, const void* p, size_t n) { for (auto* c = (const char*) p; n > 0;) { const auto k = ::write (fd, c, n); if (k < 0 && errno == EINTR) continue; if (k <= 0) return false; c += k; n -= (size_t) k; } return true; }
static bool sendMsg (int fd, std::mutex& m, Msg h, const void* data = nullptr, size_t size = 0) { h.size = (uint32_t) size; std::lock_guard<std::mutex> g (m); return writeAll (fd, &h, sizeof h) && (size == 0 || writeAll (fd, data, size)); }
// Les largeurs d'un plugin, bus par bus, d'un processus à l'autre.
static void writeSets (juce::OutputStream& o, const juce::Array<juce::AudioChannelSet>& a) { o.writeInt (a.size()); for (auto& s : a) o.writeString (s.isDisabled() ? juce::String ("disabled") : s.getSpeakerArrangementAsString()); }
static juce::AudioChannelSet setOf (const juce::String& s) { return s == "disabled" ? juce::AudioChannelSet::disabled() : juce::AudioChannelSet::fromAbbreviatedString (s); }
static juce::Array<juce::AudioChannelSet> readSets (juce::InputStream& in) { juce::Array<juce::AudioChannelSet> a; for (int n = in.readInt(); n > 0; --n) a.add (setOf (in.readString())); return a; }
static thread_local bool tlAudio = false;      // ce fil rend du son : ses réglages partent avec le bloc

// ---------------------------------------------------------------- dans l'hôte
// Les fenêtres des plugins, tenues par l'app quand c'est elle l'hôte (@see OBJRustIsolated.h). Sans elles, l'hôte n'en ouvre aucune.
struct HostWindows {
    virtual ~HostWindows() = default; std::function<void (Msg, const juce::MemoryBlock&)> send;
    virtual void command (int id, juce::AudioPluginInstance&, int what, juce::MemoryInputStream&) = 0;
    virtual void drop (int id) = 0;
    virtual bool event (NSEvent*) = 0;            // vrai : déjà servi
    virtual int owner (NSEvent*) = 0;             // l'instance dont la fenêtre reçoit cet événement, -1 sinon
    enum { Open = 1, Place, Close, Hide, Show, Front, Float, Sink, Hear, Controls, Layout, Play };
};
static std::unique_ptr<HostWindows> gWindows;
struct Editor;
struct Hosted : juce::AudioProcessorListener {
    std::unique_ptr<juce::AudioPluginInstance> p; std::shared_ptr<Editor> editor; int id = 0, latency = 0, fake = 0; std::unique_ptr<std::atomic<float>[]> ours; std::unique_ptr<std::atomic<bool>[]> stale; std::vector<float> last; int num = 0; std::atomic<double> dirtyAt { 0 }; std::atomic<int> busy { 0 }, news { 0 }; std::atomic<bool> anyStale { false };
    std::function<void (int, float)> touched; std::function<void (int, bool)> gesture;
    void mark (int i) { stale[(size_t) i].store (true, std::memory_order_relaxed); anyStale.store (true); }
    // Un réglage qui bouge sans que nous l'ayons demandé vient de la fenêtre du plugin.
    void audioProcessorParameterChanged (juce::AudioProcessor*, int i, float v) override {
        if (i < 0 || i >= num) return; const float o = ours[(size_t) i].load(); if (! std::isnan (o) && std::abs (o - v) < 1.0e-4f) return;
        ours[(size_t) i].store (NAN); mark (i); dirtyAt.store (ticksToMs (mach_absolute_time())); if (touched) touched (i, v);
    }
    void audioProcessorChanged (juce::AudioProcessor*, const ChangeDetails& d) override { if (d.programChanged || d.nonParameterStateChanged || d.latencyChanged) { dirtyAt.store (ticksToMs (mach_absolute_time())); news.fetch_or ((d.programChanged ? 1 : 0) | (d.nonParameterStateChanged ? 2 : 0)); } if (d.parameterInfoChanged) news.fetch_or (4); }
    void audioProcessorParameterChangeGestureBegin (juce::AudioProcessor*, int i) override { if (gesture) gesture (i, true); }
    void audioProcessorParameterChangeGestureEnd (juce::AudioProcessor*, int i) override { if (gesture) gesture (i, false); }
    int delay() const { return p->getLatencySamples() + fake; }
};
// La fenêtre du plugin, faite et tenue dans l'hôte. Ici elle n'est JAMAIS montrée : on la crée, on la dessine en mémoire, on dit ce qu'elle vaut.
struct Editor {
    std::unique_ptr<juce::AudioProcessorEditor> view; NSWindow* window = nil;
    struct Report { int32_t ok = 0, w = 0, h = 0, colors = 0, resizable = 0, shown = 0; double ms = 0; };
    static void spin (double s) { for (const double end = ticksToMs (mach_absolute_time()) + 1000 * s; ticksToMs (mach_absolute_time()) < end;) { @autoreleasepool { CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.01, true); while (NSEvent* e = [NSApp nextEventMatchingMask: NSEventMaskAny untilDate: nil inMode: NSDefaultRunLoopMode dequeue: YES]) [NSApp sendEvent: e]; } } }
    Report open (juce::AudioPluginInstance& p) {
        Report r; const double t0 = ticksToMs (mach_absolute_time()); [NSApplication sharedApplication]; [NSApp setActivationPolicy: NSApplicationActivationPolicyProhibited];
        view.reset (p.createEditorIfNeeded()); if (! view) return r;
        window = [[NSWindow alloc] initWithContentRect: NSMakeRect (0, 0, std::max (1, view->getWidth()), std::max (1, view->getHeight())) styleMask: NSWindowStyleMaskBorderless backing: NSBackingStoreBuffered defer: NO]; [window setReleasedWhenClosed: NO];
        view->setVisible (true); view->addToDesktop (0, (void*) [window contentView]); r.ms = ticksToMs (mach_absolute_time()) - t0; spin (0.6);
        r.ok = 1; r.w = view->getWidth(); r.h = view->getHeight(); r.resizable = view->isResizable(); r.shown = [window isVisible]; [window setContentSize: NSMakeSize (r.w, r.h)];
        @autoreleasepool { NSView* c = [window contentView]; [c layoutSubtreeIfNeeded]; if (NSBitmapImageRep* b = [c bitmapImageRepForCachingDisplayInRect: [c bounds]]) { [c cacheDisplayInRect: [c bounds] toBitmapImageRep: b]; std::set<uint32_t> seen; const auto* d = [b bitmapData]; const long row = [b bytesPerRow], px = [b bitsPerPixel] / 8; if (d && px >= 3) for (long y = 0; y < [b pixelsHigh]; y += 3) for (long x = 0; x < [b pixelsWide]; x += 3) seen.insert ((uint32_t) d[y * row + x * px] << 16 | (uint32_t) d[y * row + x * px + 1] << 8 | d[y * row + x * px + 2]); r.colors = (int) seen.size(); } }
        return r;
    }
    ~Editor() { if (view) { view->removeFromDesktop(); view.reset(); } [window close]; [window release]; }
};
static thread_local int tlHosted = -1; static PlugRegion* gRegion = nullptr;
static void onCrash (int s) { if (gRegion) gRegion->culprit.store (tlHosted); signal (s, SIG_DFL); raise (s); }
struct Blame { const int was; Blame (int id) : was (tlHosted) { tlHosted = id; } ~Blame() { tlHosted = was; } };      // ce que fait ce fil est à ce plugin

static int pluginHost (std::map<std::string, std::string>& a) {
    const int sock = atoi (a["fd"].c_str()), block = atoi (a["block"].c_str()); const double sr = atof (a["sr"].c_str());
    const int fd = shm_open (a["shm"].c_str(), O_RDWR, 0600); if (fd < 0) return 2;
    auto* r = (PlugRegion*) mmap (nullptr, sizeof (PlugRegion), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close (fd); if (r == MAP_FAILED) return 2; gRegion = r;
    for (int s : { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP }) signal (s, onCrash);
    signal (SIGPIPE, SIG_IGN); gOffline = a["offline"] == "1"; gTransport.sr = sr;
    os_workgroup_t wg = nullptr;
    { mach_port_array_t ports = nullptr; mach_msg_type_number_t n = 0; if (mach_ports_lookup (mach_task_self(), &ports, &n) == KERN_SUCCESS && n > 0 && MACH_PORT_VALID (ports[0])) wg = os_workgroup_create_with_port ("op", ports[0]); }
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();
    // Sans fenêtre à l'écran, le système endormirait ses minuteries.
    [[[NSProcessInfo processInfo] beginActivityWithOptions: NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical reason: @"audio"] retain];
    juce::AudioPluginFormatManager fm; juce::addDefaultFormatsToManager (fm);      // avec leurs fenêtres : seul l'hôte en a
    static std::atomic<Hosted*> table[kInst]; std::mutex out; std::map<int, std::unique_ptr<Hosted>> all;
    std::vector<std::thread> pool;
    for (int k = 0; k < kLanes; ++k) pool.emplace_back ([&, k] {
        double period = 0; auto hurry = [&] { if (a["rt"] != "1") return; if (const double p = r->periodMs.load (std::memory_order_relaxed); p != period) { period = p; makeRealtime (std::min (p, atof (a["wake"].c_str()))); } }; hurry();      // l'échéance promise au système : il s'autorise ce retard à chaque réveil, et une chaîne en compte des dizaines
        flushDenormals(); os_workgroup_join_token_s token; const bool joined = wg && os_workgroup_join (wg, &token) == 0;
        juce::MidiBuffer midi; midi.ensureSize (32768); auto& l = r->lanes[k]; uint32_t seen = l.req.load();
        while (! r->quit.load (std::memory_order_relaxed)) {
            if (l.req.load (std::memory_order_acquire) == seen) { waitChangeShared (l.req, seen, 200, kWait); hurry(); continue; }
            seen = l.req.load (std::memory_order_acquire); tlHead = l.head; gTransport.bpm = l.bpm; gTransport.num = l.num; gTransport.den = l.den; auto* x = l.id >= 0 && l.id < kInst ? table[l.id].load (std::memory_order_acquire) : nullptr;
            // « busy » d'abord, puis la table relue : celui qui ferme l'instance vide la table, puis attend.
            if (x) { x->busy.fetch_add (1); if (table[l.id].load() != x) { x->busy.fetch_sub (1); x = nullptr; } }
            float* ch[kMaxChannels]; for (int c = 0; c < kMaxChannels; ++c) ch[c] = l.audio[c];
            if (x) {
                tlHosted = l.id;
                if (const int s = r->victim.load (std::memory_order_relaxed) == l.id ? r->how.load() : 0) { if (s == 1) *(volatile int*) 8 = 1; else if (s == 2) for (;;) usleep (1000); }      // les pannes du banc
                const auto& ps = x->p->getParameters();
                for (int i = 0; i < l.numSets; ++i) if (const int q = l.sets[i].index; q >= 0 && q < x->num) { x->ours[(size_t) q].store (l.sets[i].v); ps[q]->setValue (l.sets[i].v); x->mark (q); }
                midi.clear(); for (int i = 0; i < l.numMidi; ++i) { const int hi = l.midi[i].b[0] & 0xf0; midi.addEvent (l.midi[i].b, hi == 0xc0 || hi == 0xd0 ? 2 : 3, (int) l.midi[i].at); }
                juce::AudioBuffer<float> b (ch, l.chans, l.n); const uint64_t t0 = mach_absolute_time(); x->p->processBlock (b, midi); l.in = t0; l.out = mach_absolute_time();
                tlHosted = -1; x->busy.fetch_sub (1);
            } else for (int c = 0; c < l.chans; ++c) memset (ch[c], 0, sizeof (float) * (size_t) l.n);
            l.done.store (seen, std::memory_order_release); wakeShared (l.done, kWait);
        }
        if (joined) os_workgroup_leave (wg, &token);
    });

    struct In { Msg m; juce::MemoryBlock data; }; std::mutex inLock; std::deque<In> todo; bool serving = false, stuckNext = false; auto* loop = CFRunLoopGetCurrent();
    auto info = [&] (Hosted& h) { Info i; auto& p = *h.p; i.ok = 1; i.ins = p.getTotalNumInputChannels(); i.outs = p.getTotalNumOutputChannels(); i.mainIn = p.getMainBusNumInputChannels(); i.mainOut = p.getMainBusNumOutputChannels(); h.latency = i.latency = h.delay(); i.params = h.num; i.tail = p.getTailLengthSeconds(); snprintf (i.name, sizeof i.name, "%s", p.getName().toRawUTF8()); return i; };
    // Les réglages qui ont bougé depuis la dernière fois : le numéro, ce que nous avions demandé, la valeur prise, son texte.
    auto values = [&] (Hosted& h, juce::OutputStream& o, bool every) {
        h.anyStale.store (false); const auto& ps = h.p->getParameters(); std::vector<int> list; for (int q = 0; q < h.num; ++q) if (const bool s = h.stale[(size_t) q].exchange (false); s || (every && ps[q]->getValue() != h.last[(size_t) q])) list.push_back (q);
        o.writeInt ((int) list.size()); for (int q : list) { const float v = ps[q]->getValue(); h.last[(size_t) q] = v; o.writeInt (q); o.writeFloat (h.ours[(size_t) q].load()); o.writeFloat (v); o.writeString (ps[q]->getCurrentValueAsText()); } return ! list.empty(); };
    // Ce qu'est le plugin : le compte rendu fixe, puis (`all`) ses noms, puis ses valeurs.
    auto describe = [&] (Hosted& h, bool whole) {
        juce::MemoryOutputStream o; const auto i = info (h); auto& p = *h.p; o.write (&i, sizeof i); o.writeBool (whole);
        if (whole) {
            const auto d = p.getPluginDescription(); if (auto x = d.createXml()) o.writeString (x->toString (juce::XmlElement::TextFormat().singleLine())); else o.writeString ({});
            for (bool in : { true, false }) { o.writeInt (p.getBusCount (in)); for (int k = 0; k < p.getBusCount (in); ++k) { auto* b = p.getBus (in, k); o.writeString (b->getName()); o.writeString (b->getCurrentLayout().isDisabled() ? juce::String ("disabled") : b->getCurrentLayout().getSpeakerArrangementAsString()); o.writeString (b->getDefaultLayout().getSpeakerArrangementAsString()); o.writeBool (b->isEnabledByDefault()); } }
            const auto& ps = p.getParameters(); auto* by = p.getBypassParameter(); o.writeInt (by ? by->getParameterIndex() : -1); o.writeBool (p.hasEditor()); o.writeInt (p.getNumPrograms()); for (int k = 0; k < p.getNumPrograms(); ++k) o.writeString (p.getProgramName (k));
            for (auto* q : ps) { o.writeString (q->getName (1024)); o.writeString (q->getLabel()); auto* hp = dynamic_cast<juce::HostedAudioProcessorParameter*> (q); o.writeString (hp ? hp->getParameterID() : juce::String (q->getParameterIndex())); o.writeFloat (q->getDefaultValue()); o.writeInt (q->getNumSteps()); o.writeInt ((q->isAutomatable() ? 1 : 0) | (q->isDiscrete() ? 2 : 0) | (q->isBoolean() ? 4 : 0) | (q->isMetaParameter() ? 8 : 0) | (q->isOrientationInverted() ? 16 : 0)); }
            for (int q = 0; q < h.num; ++q) h.mark (q);
        }
        o.writeInt (p.getCurrentProgram()); values (h, o, true); return o.getMemoryBlock(); };
    auto wire = [&] (Hosted& h) { h.touched = [&, id = h.id] (int q, float v) { Msg m; m.op = kTouched; m.id = id; m.a = q; m.v = v; sendMsg (sock, out, m); }; h.gesture = [&, id = h.id] (int q, bool on) { Msg m; m.op = kGesture; m.id = id; m.a = q; m.v = on; sendMsg (sock, out, m); }; };
    if (gWindows) gWindows->send = [&] (Msg m, const juce::MemoryBlock& b) { sendMsg (sock, out, m, b.getData(), b.getSize()); };
    // Hors du son : personne ne joue l'instance pendant `work`.
    auto aside = [&] (Hosted& h, const std::function<void()>& work) { table[h.id].store (nullptr); while (h.busy.load()) usleep (200); work(); table[h.id].store (&h); };
    auto one = [&] (In& x) {
        auto it = all.find (x.m.id); auto* h = it == all.end() ? nullptr : it->second.get(); Blame blame (x.m.id); Msg re; re.op = kReply; re.id = x.m.id; re.seq = x.m.seq;
        auto reply = [&] (const juce::MemoryBlock& b) { sendMsg (sock, out, re, b.getData(), b.getSize()); }; juce::MemoryInputStream s (x.data, false);
        if (x.m.op == kOpen) {
            if (std::exchange (stuckNext, false)) for (;;) usleep (10000);
            PluginDef d; d.identifier = s.readString(); d.name = s.readString(); d.layout = s.readString(); d.instrument = s.readBool(); d.hash = s.readInt(); d.oldHash = s.readInt(); d.program = s.readInt(); const double rate = s.readDouble(); const int size = s.readInt(); gTransport.sr = rate;
            juce::MemoryBlock st; const int bytes = s.readInt(); if (bytes > 0) s.readIntoMemoryBlock (st, bytes); d.bytes = &st;
            juce::String err; auto n = std::make_unique<Hosted>(); n->p = openInstance (fm, d, rate, size, err);
            if (n->p) {
                n->id = x.m.id; n->num = n->p->getParameters().size(); n->ours.reset (new std::atomic<float>[(size_t) n->num + 1]); n->stale.reset (new std::atomic<bool>[(size_t) n->num + 1]); n->last.assign ((size_t) n->num, NAN); for (int q = 0; q < n->num; ++q) { n->ours[(size_t) q].store (NAN); n->stale[(size_t) q].store (true); }
                for (int k = s.readInt(); k > 0; --k) { const int q = s.readInt(); const float v = s.readFloat(); if (q < n->num) { n->ours[(size_t) q].store (v); n->p->getParameters()[q]->setValue (v); } }
                wire (*n); n->p->addListener (n.get()); const auto b = describe (*n, true); table[x.m.id].store (n.get(), std::memory_order_release); all[x.m.id] = std::move (n); reply (b);
            } else { Info i; snprintf (i.err, sizeof i.err, "%s", err.toRawUTF8()); reply ({ &i, sizeof i }); }
        } else if (x.m.op == kFault) {      // les pannes des scénarios, hors du son
            if (x.m.a == 1) for (;;) usleep (10000); if (x.m.a == 2) { tlHosted = -1; abort(); } if (x.m.a == 3 && h) h->fake = (int) x.m.v; if (x.m.a == 4) stuckNext = true;
        } else if (! h) { if (x.m.seq > 0) reply ({}); }
        else if (x.m.op == kClose) {
            table[x.m.id].store (nullptr); while (h->busy.load()) usleep (200);
            if (gWindows) gWindows->drop (x.m.id); h->editor.reset(); h->p->removeListener (h); all.erase (it);
        } else if (x.m.op == kSetState) {
            for (int q = 0; q < h->num; ++q) h->ours[(size_t) q].store (NAN);
            h->touched = nullptr; h->p->setStateInformation (x.data.getData(), (int) x.data.getSize()); h->dirtyAt.store (0); wire (*h); reply (describe (*h, false));
        } else if (x.m.op == kGetState) { juce::MemoryBlock b; h->p->getStateInformation (b); reply (b); }
        else if (x.m.op == kSet) { if (x.m.a >= 0 && x.m.a < h->num) { h->ours[(size_t) x.m.a].store (x.m.v); h->p->getParameters()[x.m.a]->setValue (x.m.v); h->mark (x.m.a); } }
        else if (x.m.op == kProgram) { h->p->setCurrentProgram (x.m.a); h->dirtyAt.store (ticksToMs (mach_absolute_time())); reply (describe (*h, false)); }
        else if (x.m.op == kPrepare) { const double rate = s.readDouble(); const int size = s.readInt(); gTransport.sr = rate; aside (*h, [&] { h->p->releaseResources(); h->p->setRateAndBufferSizeDetails (rate, size); h->p->prepareToPlay (rate, size); }); reply (describe (*h, false)); }
        else if (x.m.op == kReset) aside (*h, [&] { h->p->reset(); });
        else if (x.m.op == kProbe) { juce::AudioProcessor::BusesLayout l; l.inputBuses = readSets (s); l.outputBuses = readSets (s); const char yes = h->p->checkBusesLayoutSupported (l); reply ({ &yes, 1 }); }
        else if (x.m.op == kText) { juce::MemoryOutputStream o; if (x.m.a >= 0 && x.m.a < h->num) o.writeString (h->p->getParameters()[x.m.a]->getText (x.m.v, 1024)); reply (o.getMemoryBlock()); }
        else if (x.m.op == kWindow) { if (gWindows) gWindows->command (h->id, *h->p, x.m.a, s); }
        else if (x.m.op == kEditor) { h->editor.reset(); Editor::Report e; if (x.m.a) { h->editor = std::make_shared<Editor>(); e = h->editor->open (*h->p); } reply ({ &e, sizeof e }); }
        else if (x.m.op == kTouch) h->p->getParameters()[x.m.a]->setValueNotifyingHost (x.m.v);      // comme une main sur la fenêtre du plugin
    };
    // Un plugin qui rend la main au système pendant qu'on le sert ne nous fait pas entrer deux fois.
    std::function<void()> serve = [&] { if (serving) return; serving = true; for (;;) { In x; { std::lock_guard<std::mutex> g (inLock); if (todo.empty()) break; x = std::move (todo.front()); todo.pop_front(); } @autoreleasepool { one (x); } } serving = false; };
    std::function<void()> tick = [&] {
        if (getppid() == 1) _exit (0); if (serving) return; const double t = ticksToMs (mach_absolute_time());
        for (auto& [id, h] : all) {
            Blame blame (id); Msg m; m.id = id;
            // Une latence qui change en route se dit tout de suite, que le plugin l'ait annoncée ou non.
            if (const int l = h->delay(); l != h->latency) { h->latency = m.a = l; m.op = kLatency; sendMsg (sock, out, m); }
            if (h->anyStale.load()) { juce::MemoryOutputStream o; if (values (*h, o, false)) { m.op = kValues; sendMsg (sock, out, m, o.getData(), o.getDataSize()); } }
            if (const int k = h->news.exchange (0)) { juce::MemoryOutputStream o; o.writeInt (h->p->getCurrentProgram()); values (*h, o, true); m.op = kChanged; m.a = k; sendMsg (sock, out, m, o.getData(), o.getDataSize()); }
            // Un réglage touché, 300 ms de calme : l'état entier remonte, c'est lui qui servira après un plantage.
            if (const double at = h->dirtyAt.load(); at > 0 && t - at > 300) { h->dirtyAt.store (0); juce::MemoryBlock b; h->p->getStateInformation (b); m.op = kDirty; m.a = h->latency; sendMsg (sock, out, m, b.getData(), b.getSize()); }
        } };
    // Servis aussi pendant qu'une main tient un bouton ou un menu du plugin : la boucle du système n'est alors plus la nôtre.
    CFRunLoopSourceContext sc {}; sc.info = &serve; sc.perform = [] (void* f) { (*(std::function<void()>*) f)(); }; auto* source = CFRunLoopSourceCreate (nullptr, 0, &sc); CFRunLoopAddSource (loop, source, kCFRunLoopCommonModes);
    CFRunLoopTimerContext tc {}; tc.info = &tick; auto* timer = CFRunLoopTimerCreate (nullptr, CFAbsoluteTimeGetCurrent(), 0.02, 0, 0, [] (CFRunLoopTimerRef, void* f) { (*(std::function<void()>*) f)(); }, &tc); CFRunLoopAddTimer (loop, timer, kCFRunLoopCommonModes);
    std::thread reader ([&] { for (;;) { In x; if (! readAll (sock, &x.m, sizeof x.m)) _exit (0); x.data.setSize (x.m.size); if (x.m.size && ! readAll (sock, x.data.getData(), x.m.size)) _exit (0); { std::lock_guard<std::mutex> g (inLock); todo.push_back (std::move (x)); } CFRunLoopSourceSignal (source); CFRunLoopWakeUp (loop); } });
    reader.detach();
    bool quiet = false;
    while (! r->quit.load()) @autoreleasepool {
        if (! NSApp) { CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.05, true); continue; }
        // Un plugin a fait (ou nous avons fait, pour sa fenêtre) l'objet « application » : pas d'icône dans le Dock.
        if (! quiet) { quiet = true; if ([NSApp activationPolicy] == NSApplicationActivationPolicyRegular) [NSApp setActivationPolicy: gWindows ? NSApplicationActivationPolicyAccessory : NSApplicationActivationPolicyProhibited]; }
        if (NSEvent* e = [NSApp nextEventMatchingMask: NSEventMaskAny untilDate: [NSDate dateWithTimeIntervalSinceNow: 0.05] inMode: NSDefaultRunLoopMode dequeue: YES]) { Blame blame (gWindows ? gWindows->owner (e) : -1); if (! gWindows || ! gWindows->event (e)) [NSApp sendEvent: e]; }
        [NSApp updateWindows];
    }
    _exit (0);      // les fils audio dorment, rien à sauver
}

// ---------------------------------------------------------------- ici
struct Hosts;
struct Note { Msg m; juce::MemoryBlock data; };
struct HostLink {
    std::string shm; bool unlinked = false; PlugRegion* r = nullptr; pid_t pid = -1; int sock = -1, index = 0; bool alone = false; double idleAt = 0; std::atomic<bool> dead { false }, gone { false }; std::atomic<bool> busy[kLanes] {}; std::atomic<uint64_t> since[kLanes] {}; std::atomic<int> asking { 0 }, load { 0 }; std::thread reader, writer;
    // Ce qui part vers l'hôte attend ici : une prise pleine n'arrête jamais celui qui écrit.
    std::mutex out; std::condition_variable more; std::deque<Note> queue; bool over = false;
    void post (Msg m, juce::MemoryBlock b = {}) { m.size = (uint32_t) b.getSize(); { std::lock_guard<std::mutex> g (out); if (over) return; queue.push_back ({ m, std::move (b) }); } more.notify_one(); }
    void pump() { for (;;) { Note n; { std::unique_lock<std::mutex> g (out); more.wait (g, [this] { return over || ! queue.empty(); }); if (over) return; n = std::move (queue.front()); queue.pop_front(); } if (! writeAll (sock, &n.m, sizeof n.m) || (n.m.size && ! writeAll (sock, n.data.getData(), n.m.size))) return; } }
    void shut() { { std::lock_guard<std::mutex> g (out); over = true; queue.clear(); } more.notify_all(); }
};
static thread_local double tlBudgetMs = 0;      // 0 : on attend la réponse, sans limite (rendu)
struct Remote : juce::AudioPluginInstance {
    // Ce qu'un plugin dit de lui à l'ouverture.
    struct Sheet {
        Info info; bool whole = false, editor = false; juce::PluginDescription desc; int bypass = -1, program = 0; juce::StringArray programs; struct BusOf { juce::String name; juce::AudioChannelSet now, usual; bool on; }; std::vector<BusOf> buses[2];
        struct Knob { juce::String name, label, id; float def = 0; int steps = 0, flags = 1; }; std::vector<Knob> knobs; struct Value { int i; float ours, v; juce::String text; }; std::vector<Value> values;
        static std::vector<Value> readValues (juce::InputStream& s) { std::vector<Value> out; for (int n = s.readInt(); n > 0 && ! s.isExhausted(); --n) { Value v; v.i = s.readInt(); v.ours = s.readFloat(); v.v = s.readFloat(); v.text = s.readString(); out.push_back (std::move (v)); } return out; }
        static Sheet read (const juce::MemoryBlock& b) {
            Sheet x; memcpy (&x.info, b.getData(), std::min (sizeof x.info, b.getSize())); if (b.getSize() <= sizeof x.info) return x; juce::MemoryInputStream s (b, false); s.setPosition ((juce::int64) sizeof x.info); x.whole = s.readBool();
            if (x.whole) {
                if (auto e = juce::parseXML (s.readString())) x.desc.loadFromXml (*e);
                for (auto& l : x.buses) for (int n = s.readInt(); n > 0; --n) { BusOf o; o.name = s.readString(); o.now = setOf (s.readString()); o.usual = setOf (s.readString()); o.on = s.readBool(); l.push_back (o); }
                x.bypass = s.readInt(); x.editor = s.readBool(); for (int n = s.readInt(); n > 0; --n) x.programs.add (s.readString());
                for (int n = x.info.params; n > 0; --n) { Knob k; k.name = s.readString(); k.label = s.readString(); k.id = s.readString(); k.def = s.readFloat(); k.steps = s.readInt(); k.flags = s.readInt(); x.knobs.push_back (std::move (k)); }
            }
            x.program = s.readInt(); x.values = readValues (s); return x;
        }
    };
    struct Knob : juce::AudioPluginInstance::HostedParameter {
        Remote& r; const int i; const Sheet::Knob is; std::atomic<float> v { NAN }; juce::String text; float textOf = NAN; Knob (Remote& x, int k, Sheet::Knob s) : r (x), i (k), is (std::move (s)) {}
        float getValue() const override { const float x = v.load(); return std::isnan (x) ? is.def : x; } float getDefaultValue() const override { return is.def; }
        void setValue (float x) override; juce::String getText (float, int) const override;
        juce::String getName (int n) const override { return is.name.substring (0, n); } juce::String getLabel() const override { return is.label; } juce::String getParameterID() const override { return is.id; } float getValueForText (const juce::String& t) const override { return t.getFloatValue(); }
        bool isAutomatable() const override { return is.flags & 1; } bool isDiscrete() const override { return is.flags & 2; } bool isBoolean() const override { return is.flags & 4; } bool isMetaParameter() const override { return is.flags & 8; } bool isOrientationInverted() const override { return is.flags & 16; } int getNumSteps() const override { return is.steps; }
    };
    Hosts& pool; PluginDef def; int id; Sheet sheet; Info info; std::vector<Knob*> knobs; std::atomic<HostLink*> host { nullptr }; mutable std::mutex stateLock; juce::MemoryBlock state; std::atomic<bool> off { false }, crashed { false }; std::atomic<int> touches { 0 }; std::atomic<double> pokedMs { 0 };
    std::vector<double> crashes, doubts; HostLink* next = nullptr; int nextSeq = 0, death = -1;      // sous `pool.lock` : ses plantages, ceux où il n'est que suspect, et l'hôte où il est en train de rouvrir
    bool window = false; std::atomic<int> rate { 0 }, size { 0 }; int openRate = 0, openSize = 0;      // open… : ceux demandés à l'hôte où il rouvre
    Lane::Set sets[kSets]; int numSets = 0; HostLink* lateHost = nullptr; int lateLane = -1; uint32_t lateReq = 0; bool fresh = false; std::atomic<long> misses { 0 }; long calls = 0, back = 0; double worstMs = 0, worstIn = 0, worstGo = 0, worstBack = 0; long worstCall = 0, longs = 0;      // le pire aller-retour, et la part passée dans le plugin
    static BusesProperties buses (const Sheet& s) { BusesProperties b; for (int d = 0; d < 2; ++d) for (auto& x : s.buses[d]) b.addBus (d == 0, x.name, x.now.isDisabled() ? x.usual : x.now, ! x.now.isDisabled()); return b; }
    Remote (Hosts& h, const PluginDef& d, int k, Sheet s, HostLink* l) : juce::AudioPluginInstance (buses (s)), pool (h), def (d), id (k), sheet (std::move (s)), info (sheet.info), host (l) {
        def.bytes = nullptr; if (d.bytes) state = *d.bytes; else if (def.state.isNotEmpty()) state.fromBase64Encoding (def.state);
        for (int q = 0; q < (int) sheet.knobs.size(); ++q) { auto p = std::make_unique<Knob> (*this, q, sheet.knobs[(size_t) q]); knobs.push_back (p.get()); addHostedParameter (std::move (p)); }
        take (sheet.values, true); sheet.values.clear(); setLatencySamples (info.latency);
    }
    // Les valeurs et leurs textes, dits par l'hôte. Une valeur que nous avons changée depuis l'emporte sur la sienne.
    void take (const std::vector<Sheet::Value>& l, bool anyway) { std::lock_guard<std::mutex> g (stateLock); for (auto& x : l) if (x.i >= 0 && x.i < (int) knobs.size()) { auto& k = *knobs[(size_t) x.i]; const float mine = k.v.load(); if (anyway || std::isnan (mine) || std::isnan (x.ours) || mine == x.ours) { k.v.store (x.v); k.text = x.text; k.textOf = x.v; } } }
    ~Remote() override;
    HostLink* alive() const { auto* h = host.load(); return h && ! h->dead.load() ? h : nullptr; }
    void processBlock (juce::AudioBuffer<float>&, juce::MidiBuffer&) override;
    void setStateInformation (const void*, int) override;
    void getStateInformation (juce::MemoryBlock&) override;
    void prepareToPlay (double, int) override; void reset() override; bool isBusesLayoutSupported (const BusesLayout&) const override;
    const juce::String getName() const override { return info.name; } void releaseResources() override {} double getTailLengthSeconds() const override { return info.tail; }
    bool acceptsMidi() const override { return true; } bool producesMidi() const override { return false; } juce::AudioProcessorEditor* createEditor() override { return nullptr; } bool hasEditor() const override { return sheet.editor; }
    juce::AudioProcessorParameter* getBypassParameter() const override { return sheet.bypass >= 0 && sheet.bypass < (int) knobs.size() ? knobs[(size_t) sheet.bypass] : nullptr; }
    int getNumPrograms() override { return std::max (1, sheet.programs.size()); } int getCurrentProgram() override { return sheet.program; } void setCurrentProgram (int) override; const juce::String getProgramName (int k) override { return sheet.programs[k]; } void changeProgramName (int, const juce::String&) override {}
    void fillInPluginDescription (juce::PluginDescription& d) const override { d = sheet.desc; if (d.name.isEmpty()) d.name = info.name; }
    // Fil principal : ce que l'hôte a dit de l'instance après un état, un programme, une préparation.
    void absorb (const juce::MemoryBlock& b) { auto s = Sheet::read (b); if (! s.info.ok) return; info = s.info; sheet.program = s.program; take (s.values, true); if (info.latency != getLatencySamples()) setLatencySamples (info.latency); }
};

// Les hôtes. Les instances d'une même sorte vont ensemble : certains plugins se parlent (Pro-Q 4). Le coupable d'un plantage part seul dans le sien.
struct Hosts {
    std::string exe; int count; double sr; int block; bool rt; mach_port_t port; double hangMs; double wakeMs = 1; bool offline = gOffline, windows = false, unseen = false;      // unseen : ses fenêtres sont faites, jamais montrées (les scénarios)
    // Attendre un plugin a une limite (l'app) ; au-delà il est dit bloqué, et c'est l'utilisateur qui tranche. 0 : le banc, sans limite.
    double limitMs = 0; double patience() const { return limitMs > 0 ? std::min (2000.0, limitMs) : 0; }      // ce que le fil principal attend une réponse : au-delà elle arrivera d'elle-même
    static constexpr double kForgetMs = 600000; static constexpr int kMost = 3;
    std::vector<std::unique_ptr<HostLink>> hosts;      // jamais raccourcie : le fil audio garde des pointeurs
    std::map<std::string, HostLink*> home; std::map<int, Remote*> remotes; std::map<int, std::vector<Note>> early; std::mutex lock; int ids = 0, seqs = 0, made = 0; std::function<void()> onNews; std::mutex newsLock; std::deque<Note> news;
    struct Ticket { PluginDef d; juce::MemoryBlock state; int seq = -1, id = 0, tries = 0, own = 0, rate = 0, size = 0; HostLink* h = nullptr; std::atomic<bool> off { false }; };
    struct Pend { HostLink* h; int id, op; double since; juce::String name; bool left = false; };      // left : plus personne n'attend la réponse
    std::mutex got; std::condition_variable cv; std::map<int, juce::MemoryBlock> replies; std::map<int, Pend> pending; std::map<int, std::weak_ptr<Ticket>> opening; std::map<juce::String, std::deque<std::shared_ptr<Ticket>>> ahead;
    struct Death { int index, n, left; std::string name; uint64_t t0; }; std::vector<Death> deaths;
    std::atomic<bool> quit { false }; std::thread watch; std::vector<std::string> log; std::atomic<int> falls { 0 }; int backAfter = -1;      // backAfter : banc hors ligne, silences avant le retour

    Hosts (std::string e, int n, double s, int b, bool r, mach_port_t p, double hang) : exe (std::move (e)), count (n), sr (s), block (b), rt (r), port (p), hangMs (hang) { signal (SIGPIPE, SIG_IGN); watch = std::thread ([this] { survey(); }); }
    ~Hosts() {
        quit.store (true); watch.join();
        for (auto& h : hosts) { h->r->quit.store (1); h->shut(); shutdown (h->sock, SHUT_RDWR); int st; if (! h->gone.load()) { kill (h->pid, SIGKILL); waitpid (h->pid, &st, 0); } if (h->reader.joinable()) h->reader.join(); if (h->writer.joinable()) h->writer.join(); close (h->sock); shm_unlink (h->shm.c_str()); munmap (h->r, sizeof (PlugRegion)); }
    }
    static double nowMs() { return ticksToMs (mach_absolute_time()); }
    void say (const std::string& s) { std::lock_guard<std::mutex> g (got); if (log.size() < 1000) log.push_back (s); }
    HostLink* spawn (bool alone) {          // `lock` tenu
        auto h = std::make_unique<HostLink>(); h->index = made++; h->alone = alone; h->shm = "/opr." + std::to_string (getpid()) + "." + std::to_string ((uintptr_t) this % 9973) + "." + std::to_string (h->index);
        const int fd = shm_open (h->shm.c_str(), O_RDWR | O_CREAT | O_EXCL, 0600); if (fd < 0) return nullptr; if (ftruncate (fd, sizeof (PlugRegion)) != 0) { close (fd); shm_unlink (h->shm.c_str()); return nullptr; }
        void* m = mmap (nullptr, sizeof (PlugRegion), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close (fd); auto undo = [&] { if (m != MAP_FAILED) munmap (m, sizeof (PlugRegion)); shm_unlink (h->shm.c_str()); return nullptr; }; if (m == MAP_FAILED) return undo();
        h->r = new (m) PlugRegion; h->r->periodMs.store (1000.0 * block / sr); int sv[2]; if (socketpair (AF_UNIX, SOCK_STREAM, 0, sv) != 0) return undo(); h->sock = sv[0]; fcntl (sv[0], F_SETFD, FD_CLOEXEC);
        for (int s : sv) { int big = 1 << 20; setsockopt (s, SOL_SOCKET, SO_SNDBUF, &big, sizeof big); setsockopt (s, SOL_SOCKET, SO_RCVBUF, &big, sizeof big); }
        std::vector<std::string> v = { exe, "pluginhost", "--shm=" + h->shm, "--fd=" + std::to_string (sv[1]), "--block=" + std::to_string (block), "--sr=" + std::to_string (sr), std::string ("--rt=") + (rt ? "1" : "0"), "--wake=" + std::to_string (wakeMs), std::string ("--offline=") + (offline ? "1" : "0"), std::string ("--windows=") + (windows ? "1" : unseen ? "2" : "0") };
        std::vector<char*> av; for (auto& s : v) av.push_back (s.data()); av.push_back (nullptr);
        if (port != MACH_PORT_NULL) mach_ports_register (mach_task_self(), &port, 1);
        // Rien d'autre que sa prise ne passe à l'hôte : un son ouvert dont il hériterait empêcherait d'éjecter un disque.
        posix_spawn_file_actions_t fa; posix_spawn_file_actions_init (&fa); posix_spawnattr_t at; posix_spawnattr_init (&at); sigset_t none, dfl; sigemptyset (&none); sigfillset (&dfl); posix_spawnattr_setsigmask (&at, &none); posix_spawnattr_setsigdefault (&at, &dfl);
        posix_spawnattr_setflags (&at, (short) (POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)); for (int k : { 0, 1, 2 }) if (fcntl (k, F_GETFD) != -1) posix_spawn_file_actions_addinherit_np (&fa, k); posix_spawn_file_actions_addinherit_np (&fa, sv[1]);
        const int no = posix_spawn (&h->pid, exe.c_str(), &fa, &at, av.data(), environ); posix_spawn_file_actions_destroy (&fa); posix_spawnattr_destroy (&at); close (sv[1]); if (no != 0) { close (sv[0]); return undo(); }
        auto* q = h.get(); h->reader = std::thread ([this, q] { listen (q); }); h->writer = std::thread ([q] { q->pump(); }); hosts.push_back (std::move (h)); return q;
    }
    void tell (Msg m, juce::MemoryBlock b) { if (! onNews) return; { std::lock_guard<std::mutex> g (newsLock); news.push_back ({ m, std::move (b) }); } onNews(); }
    void listen (HostLink* h) {
        for (Msg m; readAll (h->sock, &m, sizeof m);) {
            juce::MemoryBlock b (m.size); if (m.size && ! readAll (h->sock, b.getData(), m.size)) return;
            if (! h->unlinked) { h->unlinked = true; shm_unlink (h->shm.c_str()); }      // il l'a ouverte : le nom ne sert plus, et rien ne reste même après un kill -9
            if (m.op == kReply) {
                Pend p { nullptr, 0, 0, 0, {}, true }; { std::lock_guard<std::mutex> g (got); if (auto it = pending.find (m.seq); it != pending.end()) { p = it->second; pending.erase (it); h->asking--; if (! p.left) replies[m.seq] = std::move (b); } } cv.notify_all();
                // Personne ne l'attendait plus : ce qu'elle apprend de l'instance vaut encore.
                if (p.left && (p.op == kSetState || p.op == kPrepare || p.op == kProgram)) tell (m, std::move (b)); else if (p.left && p.op == kOpen) { Msg c; c.op = kClose; c.id = p.id; h->post (c); h->load--; } continue;
            }
            std::lock_guard<std::mutex> g (lock); auto it = remotes.find (m.id); if (it == remotes.end()) { if (m.op == kLatency || m.op == kValues) if (auto& e = early[m.id]; e.size() < 64) e.push_back ({ m, std::move (b) }); continue; } heard (*it->second, m, std::move (b));
        }
    }
    void heard (Remote& r, const Msg& m, juce::MemoryBlock b) {          // `lock` tenu
        if (m.op == kTouched) { if (m.a >= 0 && m.a < (int) r.knobs.size()) r.knobs[(size_t) m.a]->v.store (m.v); r.touches++; if (const double t = r.pokedMs.exchange (0); t > 0) say ("{\"touched\":" + std::to_string (m.a) + ",\"ms\":" + std::to_string (nowMs() - t) + "}"); }
        else if (m.op == kDirty) { std::lock_guard<std::mutex> s (r.stateLock); r.state = std::move (b); return; }
        else if (m.op == kValues) { juce::MemoryInputStream s (b, false); r.take (Remote::Sheet::readValues (s), false); return; }
        else if (m.op == kChanged) { juce::MemoryInputStream s (b, false); s.readInt(); r.take (Remote::Sheet::readValues (s), false); }
        tell (m, std::move (b));
    }
    // Vrai : la réponse est là. Faux : l'hôte est mort, ou la limite est passée (la demande reste en cours, mais plus personne ne l'attend).
    bool wait (int seq, HostLink* h, juce::MemoryBlock& out, double ms = 0) {
        const double t0 = nowMs(); std::unique_lock<std::mutex> g (got);
        for (;;) {
            if (auto it = replies.find (seq); it != replies.end()) { out = std::move (it->second); replies.erase (it); return true; }
            if (h->gone.load()) return false;
            // Déjà bloqué par une demande plus ancienne : attendre encore n'apprendrait rien.
            bool jam = false; if (limitMs > 0) for (auto& [k, p] : pending) jam |= p.h == h && k < seq && nowMs() - p.since > patience();
            if (ms > 0 && (jam || nowMs() - t0 > ms)) { if (auto it = pending.find (seq); it != pending.end()) it->second.left = true; return false; }
            cv.wait_for (g, std::chrono::milliseconds (ms > 0 ? std::max (1, (int) std::min (50.0, ms - (nowMs() - t0))) : 50));
        }
    }
    juce::MemoryBlock pack (const PluginDef& d, const juce::MemoryBlock& st, const std::vector<std::pair<int, float>>& vals, double sr, int block) {
        juce::MemoryOutputStream o; o.writeString (d.identifier); o.writeString (d.name); o.writeString (d.layout); o.writeBool (d.instrument); o.writeInt (d.hash); o.writeInt (d.oldHash); o.writeInt (d.program); o.writeDouble (sr); o.writeInt (block); o.writeInt ((int) st.getSize()); o.write (st.getData(), st.getSize());
        o.writeInt ((int) vals.size()); for (auto& [i, v] : vals) { o.writeInt (i); o.writeFloat (v); } return o.getMemoryBlock();
    }
    int ask (HostLink* h, int op, int id, juce::MemoryBlock b, const juce::String& name, int a = 0, float v = 0) { Msg m; m.op = op; m.id = id; m.a = a; m.v = v; { std::lock_guard<std::mutex> g (got); m.seq = ++seqs; pending[m.seq] = { h, id, op, nowMs(), name }; h->asking++; } h->post (m, std::move (b)); return m.seq; }
    HostLink* place (const PluginDef& d) {          // `lock` tenu
        auto& h = home[d.identifier.toStdString()]; if (h && ! h->dead.load()) return h;
        std::vector<HostLink*> v; for (auto& x : hosts) if (! x->alone && ! x->dead.load()) v.push_back (x.get());
        if ((int) v.size() < count) return h = spawn (false);
        return h = *std::min_element (v.begin(), v.end(), [] (auto* a, auto* b) { return a->load.load() < b->load.load(); });
    }
    static juce::String key (const PluginDef& d) { return d.uid + "|" + d.identifier + "|" + juce::String (d.state.hashCode64()); }
    // Tout demander d'abord : les hôtes ouvrent leurs plugins en même temps.
    void prefetch (const std::vector<PluginDef>& defs, const std::function<bool (const PluginDef&)>& want) { for (auto& d : defs) if (want (d)) ahead[key (d)].push_back (begin (d)); }
    std::shared_ptr<Ticket> begin (const PluginDef& d) {
        auto t = std::make_shared<Ticket>(); t->d = d; if (d.bytes) t->state = *d.bytes; else if (d.state.isNotEmpty()) t->state.fromBase64Encoding (d.state); t->d.bytes = nullptr; t->d.autos.clear();
        std::lock_guard<std::mutex> g (lock); do t->id = ids++ % kInst; while (remotes.count (t->id)); send (*t, false); { std::lock_guard<std::mutex> s (got); opening[t->id] = t; } return t;
    }
    void send (Ticket& t, bool alone) { early.erase (t.id); t.h = alone ? spawn (true) : place (t.d); if (! t.h) return; t.h->load++; t.rate = (int) sr; t.size = block; t.seq = ask (t.h, kOpen, t.id, pack (t.d, t.state, {}, sr, block), t.d.name); }          // `lock` tenu
    enum Turn { Waiting, Ready, Failed };
    // Où en est une ouverture. Un plugin qui emporte son hôte en s'ouvrant a une seconde chance, seul.
    Turn poll (Ticket& t, std::unique_ptr<Remote>& out, juce::String& err) {
        if (! t.h) { err = "no host"; return Failed; } juce::MemoryBlock b; { std::lock_guard<std::mutex> g (got); if (auto it = replies.find (t.seq); it != replies.end()) { b = std::move (it->second); replies.erase (it); } else if (! t.h->gone.load()) return Waiting; }
        if (b.getSize() == 0) {
            if (t.off.load()) { err = kStopped; return Failed; } const int bad = t.h->r->culprit.load(); if (bad == t.id || (bad < 0 && t.h->alone)) ++t.own; if (t.own >= 2 || ++t.tries >= 6) { err = kCrashes; return Failed; }
            std::lock_guard<std::mutex> g (lock); send (t, t.own > 0 || t.tries >= 3); return Waiting;
        }
        auto s = Remote::Sheet::read (b); std::lock_guard<std::mutex> g (lock); { std::lock_guard<std::mutex> q (got); opening.erase (t.id); } if (! s.info.ok) { t.h->load--; err = s.info.err[0] ? s.info.err : "ERROR! - This plugin couldn't be loaded!"; return Failed; }
        t.d.bytes = &t.state; out = std::make_unique<Remote> (*this, t.d, t.id, std::move (s), t.h); t.d.bytes = nullptr; out->rate = t.rate; out->size = t.size; remotes[t.id] = out.get();
        for (auto& n : early[t.id]) heard (*out, n.m, std::move (n.data)); early.erase (t.id); return Ready;
    }
    static constexpr const char* kStopped = "!stopped"; static constexpr const char* kCrashes = "!crashes";      // l'app les traduit
    // `late` : la limite passée, l'ouverture continue sans nous, à reprendre par `poll`.
    std::unique_ptr<juce::AudioPluginInstance> open (const PluginDef& d, juce::String& err, std::shared_ptr<Ticket>* late = nullptr) {
        std::shared_ptr<Ticket> t; if (auto q = ahead.find (key (d)); q != ahead.end() && ! q->second.empty()) { t = q->second.front(); q->second.pop_front(); } else t = begin (d);
        const double t0 = nowMs(); std::unique_ptr<Remote> r;
        for (;;) {
            const auto s = poll (*t, r, err); if (s == Ready) return r; if (s == Failed) return nullptr;
            if (late && limitMs > 0 && (nowMs() - t0 > limitMs || jammed (t->h, t->seq))) { *late = t; return nullptr; }
            std::unique_lock<std::mutex> g (got); if (replies.count (t->seq) == 0) cv.wait_for (g, std::chrono::milliseconds (20));
        }
    }
    // Personne ne veut plus de cette ouverture.
    void drop (Ticket& t) { std::lock_guard<std::mutex> g (got); opening.erase (t.id); if (replies.erase (t.seq) > 0) { Msg c; c.op = kClose; c.id = t.id; t.h->post (c); t.h->load--; } else if (auto it = pending.find (t.seq); it != pending.end()) it->second.left = true; }
    bool jammed (HostLink* h, int seq) { std::lock_guard<std::mutex> g (got); for (auto& [k, p] : pending) if (p.h == h && k < seq && nowMs() - p.since > limitMs) return true; return false; }
    // ---------------- un plugin qui ne répond pas
    struct Stuck { int seq, id; juce::String name; double ms; };
    std::vector<Stuck> stuck() { std::vector<Stuck> out; if (limitMs <= 0) return out; std::set<HostLink*> seen; std::lock_guard<std::mutex> g (got); const double t = nowMs(); for (auto& [k, p] : pending) if (! p.h->gone.load() && seen.insert (p.h).second && t - p.since > limitMs) out.push_back ({ k, p.id, p.name, t - p.since }); return out; }
    // Il est éteint, et son hôte avec lui ; les autres reviennent d'eux-mêmes.
    void condemn (int seq) {
        std::lock_guard<std::mutex> g (lock); HostLink* h = nullptr; int id = -1; std::shared_ptr<Ticket> t; { std::lock_guard<std::mutex> q (got); auto it = pending.find (seq); if (it == pending.end()) return; h = it->second.h; id = it->second.id; if (auto o = opening.find (id); o != opening.end()) t = o->second.lock(); }
        if (t) t->off.store (true); if (auto it = remotes.find (id); it != remotes.end()) { it->second->off.store (true); say ("{\"stopped\":" + quoted (it->second->info.name) + "}"); }
        h->r->culprit.store (id); h->dead.store (true); kill (h->pid, SIGKILL);
    }
    static std::string quoted (const juce::String& s) { return juce::JSON::toString (juce::var (s)).toStdString(); }
    // Éteint après ses plantages, ou à la demande : l'utilisateur le rallume.
    void again (Remote& r) { std::lock_guard<std::mutex> g (lock); if (! r.off.exchange (false)) return; r.crashed.store (false); r.crashes.clear(); r.doubts.clear(); reopen (r, true); }
    void reopen (Remote& r, bool alone) {          // `lock` tenu
        auto* to = alone ? spawn (true) : place (r.def); r.host.store (nullptr); r.next = to; if (! to) { r.off.store (true); return; } to->load++; r.openRate = (int) sr; r.openSize = block; juce::MemoryBlock st; { std::lock_guard<std::mutex> g (r.stateLock); st = r.state; }
        std::vector<std::pair<int, float>> vals; for (auto* k : r.knobs) if (const float v = k->v.load(); ! std::isnan (v)) vals.push_back ({ k->i, v }); r.nextSeq = ask (to, kOpen, r.id, pack (r.def, st, vals, sr, block), r.info.name);
    }
    // Fil principal : une autre fréquence, un autre bloc. Les instances sont préparées une par une par qui les tient.
    void retune (double rate, int n) { std::lock_guard<std::mutex> g (lock); sr = rate; block = n; for (auto& h : hosts) if (! h->gone.load()) h->r->periodMs.store (1000.0 * n / rate); }
    // Fil principal : les nouvelles des hôtes, dans l'ordre. Celles des fenêtres vont à `other`.
    void deliver (const std::function<void (Remote&, const Msg&, const juce::MemoryBlock&)>& other) {
        std::deque<Note> l; { std::lock_guard<std::mutex> g (newsLock); l.swap (news); }
        for (auto& [m, b] : l) {
            Remote* r = nullptr; { std::lock_guard<std::mutex> g (lock); if (auto it = remotes.find (m.id); it != remotes.end()) r = it->second; } if (! r) continue; auto* k = m.a >= 0 && m.a < (int) r->knobs.size() ? r->knobs[(size_t) m.a] : nullptr;
            if (m.op == kReply) r->absorb (b);
            else if (m.op == kTouched) { if (k) k->sendValueChangedMessageToListeners (m.v); }
            else if (m.op == kGesture) { if (k) { if (m.v > 0) k->beginChangeGesture(); else k->endChangeGesture(); } }
            else if (m.op == kLatency) { r->info.latency = m.a; if (m.a != r->getLatencySamples()) r->setLatencySamples (m.a); }
            else if (m.op == kChanged) { juce::MemoryInputStream s (b, false); r->sheet.program = s.readInt(); r->updateHostDisplay (juce::AudioProcessorListener::ChangeDetails{}.withProgramChanged (m.a & 1).withNonParameterStateChanged (m.a & 2).withParameterInfoChanged (m.a & 4)); }
            else other (*r, m, b);
        }
    }
    // ---------------- le banc : pannes et gestes sur la fenêtre d'un plugin
    void killHost (int k) { std::lock_guard<std::mutex> g (lock); int i = 0; for (auto& h : hosts) if (! h->gone.load() && i++ == k) { h->dead.store (true); kill (h->pid, SIGKILL); return; } }
    void sabotage (Remote& r, int how) { if (auto* h = r.host.load()) { h->r->how.store (how); h->r->victim.store (r.id); } }
    void poke (Remote& r, int op, int a, float v) { if (auto* h = r.host.load()) { r.pokedMs.store (nowMs()); Msg m; m.op = op; m.id = r.id; m.a = a; m.v = v; h->post (m); } }
    double cpu() { double t = 0; std::lock_guard<std::mutex> g (lock); for (auto& h : hosts) if (! h->gone.load()) t += cpuOf (h->pid); return t; }
    std::vector<pid_t> pids() { std::vector<pid_t> v; std::lock_guard<std::mutex> g (lock); for (auto& h : hosts) if (! h->gone.load()) v.push_back (h->pid); return v; }
    // ---------------- la surveillance
    void survey() {
        while (! quit.load()) {
            usleep (3000); std::vector<HostLink*> v; { std::lock_guard<std::mutex> g (lock); for (auto& h : hosts) if (! h->gone.load()) v.push_back (h.get()); }
            for (auto* h : v) {
                const uint64_t t = mach_absolute_time(); int st;
                for (int k = 0; k < kLanes && ! h->dead.load(); ++k) if (const uint64_t s = h->since[k].load(); s && h->r->lanes[k].req.load() != h->r->lanes[k].done.load() && ticksToMs (t - std::min (s, t)) > (h->asking.load() ? 10 * hangMs : hangMs)) {
                    h->r->culprit.store (h->r->lanes[k].id); h->dead.store (true); kill (h->pid, SIGKILL); say ("{\"hung\":" + std::to_string (h->index) + "}"); break;
                }
                if (waitpid (h->pid, &st, WNOHANG) == h->pid) revive (h, t);
            }
            settle(); if (limitMs > 0) rest();
        }
    }
    static int recent (std::vector<double>& l) { const double t = nowMs(); l.push_back (t); l.erase (std::remove_if (l.begin(), l.end(), [&] (double x) { return t - x > kForgetMs; }), l.end()); return (int) l.size(); }
    // Le coupable part seul dans le sien ; à trois fois il est éteint. Une mort sans coupable nommé compte pour chacun de ses occupants : à trois
    // fois, chacun repart seul, et la suivante aura un nom.
    void revive (HostLink* h, uint64_t t0) {
        if (! quit.load() && h->r->quit.load() == 0) ++falls; h->dead.store (true); h->gone.store (true); h->shut(); for (auto& l : h->r->lanes) wakeShared (l.done, kWait);
        { std::lock_guard<std::mutex> g (got); for (auto it = pending.begin(); it != pending.end();) it = it->second.h == h ? pending.erase (it) : std::next (it); } cv.notify_all();
        std::lock_guard<std::mutex> g (lock); shm_unlink (h->shm.c_str()); for (auto& [k, x] : home) if (x == h) x = nullptr;
        std::vector<Remote*> here; for (auto& [id, r] : remotes) if (r->host.load() == h || r->next == h) here.push_back (r); int waiting = 0; { std::lock_guard<std::mutex> q (got); for (auto& [id, w] : opening) if (auto t = w.lock(); t && t->h == h) ++waiting; }
        int bad = h->r->culprit.load(); if (bad < 0 && here.size() == 1 && waiting == 0) bad = here[0]->id; Death d { h->index, (int) here.size(), 0, {}, t0 };
        HostLink* together = nullptr;
        for (auto* r : here) {
            r->next = nullptr; if (r->window) { Msg m; m.op = kGone; m.id = r->id; tell (m, {}); }
            const bool mine = r->id == bad; if (mine) d.name = r->info.name;
            if (r->off.load() || (mine && recent (r->crashes) >= kMost)) { r->host.store (nullptr); if (! r->off.exchange (true)) r->crashed.store (true), say ("{\"given_up\":" + quoted (r->info.name) + "}"); Msg m; m.op = kChanged; m.id = r->id; m.a = 0; juce::MemoryOutputStream o; o.writeInt (r->sheet.program); tell (m, o.getMemoryBlock()); continue; }
            const bool alone = mine || h->alone || (bad < 0 && recent (r->doubts) >= kMost); if (! alone && ! together) together = spawn (false); if (! alone && together) home[r->def.identifier.toStdString()] = together;
            reopen (*r, alone); if (r->next) { r->death = (int) deaths.size(); ++d.left; }
        }
        deaths.push_back (d); if (d.left == 0) report (deaths.back());
    }
    void report (const Death& d) { say ("{\"died\":" + std::to_string (d.index) + ",\"instances\":" + std::to_string (d.n) + ",\"culprit\":" + quoted (juce::String::fromUTF8 (d.name.c_str())) + ",\"back_ms\":" + std::to_string (ticksToMs (mach_absolute_time() - d.t0)) + "}"); }
    // Ceux qui rouvrent : chacun rejoue dès que son hôte l'a.
    void settle() {
        std::lock_guard<std::mutex> g (lock); const double t = nowMs();
        for (auto& [id, r] : remotes) if (r->next) {
            juce::MemoryBlock b; double since = 0; { std::lock_guard<std::mutex> q (got); if (auto it = replies.find (r->nextSeq); it != replies.end()) { b = std::move (it->second); replies.erase (it); } else if (auto p = pending.find (r->nextSeq); p != pending.end()) since = p->second.since; }
            auto* to = r->next; if (b.getSize() == 0) { if (since > 0 && limitMs > 0 && t - since > 3 * limitMs && ! to->dead.load()) { to->r->culprit.store (id); to->dead.store (true); kill (to->pid, SIGKILL); } continue; }
            r->next = nullptr; const auto s = Remote::Sheet::read (b); if (s.info.ok && (int) s.knobs.size() == (int) r->knobs.size()) { r->take (s.values, false); r->host.store (to, std::memory_order_release); if (r->openRate != (int) sr || r->openSize != block) { juce::MemoryOutputStream o; o.writeDouble (sr); o.writeInt (block); const int seq = ask (to, kPrepare, id, o.getMemoryBlock(), r->info.name); std::lock_guard<std::mutex> q (got); if (auto it = pending.find (seq); it != pending.end()) it->second.left = true; } Msg m; m.op = kLatency; m.id = id; m.a = s.info.latency; tell (m, {}); } else { to->load--; r->off.store (true); }
            if (r->death >= 0 && r->death < (int) deaths.size()) { auto& d = deaths[(size_t) r->death]; r->death = -1; if (--d.left == 0) report (d); }
        }
    }
    // Un hôte vide depuis une demi-minute rend sa mémoire.
    void rest() { std::lock_guard<std::mutex> g (lock); const double t = nowMs(); for (auto& h : hosts) if (! h->dead.load()) { if (h->load.load() > 0) h->idleAt = 0; else if (h->idleAt == 0) h->idleAt = t; else if (t - h->idleAt > 30000) { h->dead.store (true); h->r->quit.store (1); for (auto& [k, x] : home) if (x == h.get()) x = nullptr; } } }
};
inline void Remote::Knob::setValue (float x) {
    v.store (x, std::memory_order_relaxed); if (tlAudio) { if (r.numSets < kSets) r.sets[r.numSets++] = { i, x }; return; }
    if (auto* h = r.alive()) { Msg m; m.op = kSet; m.id = r.id; m.a = i; m.v = x; h->post (m); }
}
// Le texte de la valeur en place est déjà là ; celui d'une autre se demande, sans insister.
inline juce::String Remote::Knob::getText (float x, int n) const {
    { std::lock_guard<std::mutex> g (r.stateLock); if (x == textOf) return text.substring (0, n); }
    if (auto* h = r.alive()) { juce::MemoryBlock b; const int seq = r.pool.ask (h, kText, r.id, {}, r.info.name, i, x); if (r.pool.wait (seq, h, b, 50) && b.getSize() > 0) { juce::MemoryInputStream s (b, false); return s.readString().substring (0, n); } }
    return juce::String (x, 2);
}
inline Remote::~Remote() { std::lock_guard<std::mutex> g (pool.lock); pool.remotes.erase (id); Msg m; m.op = kClose; m.id = id; for (auto* h : { host.load(), next }) if (h && ! h->dead.load()) { h->load--; h->post (m); } if (next) { std::lock_guard<std::mutex> q (pool.got); pool.replies.erase (nextSeq); if (auto it = pool.pending.find (nextSeq); it != pool.pending.end()) { it->second.op = 0; it->second.left = true; } } }
inline void Remote::setStateInformation (const void* p, int n) {
    juce::MemoryBlock b (p, (size_t) n), re; { std::lock_guard<std::mutex> g (stateLock); state = b; } for (auto* k : knobs) k->v.store (NAN);
    auto* h = alive(); if (! h) return; const int seq = pool.ask (h, kSetState, id, std::move (b), info.name); if (pool.wait (seq, h, re, pool.patience())) absorb (re);
}
// L'état de maintenant, demandé à l'hôte ; s'il tarde ou n'est plus là, le dernier connu.
inline void Remote::getStateInformation (juce::MemoryBlock& b) {
    if (auto* h = pool.limitMs > 0 ? alive() : nullptr) { juce::MemoryBlock re; const int seq = pool.ask (h, kGetState, id, {}, info.name); if (pool.wait (seq, h, re, pool.patience()) && re.getSize() > 0) { std::lock_guard<std::mutex> g (stateLock); state = std::move (re); } }
    std::lock_guard<std::mutex> g (stateLock); b = state;
}
inline void Remote::prepareToPlay (double r, int n) { rate = (int) r; size = n; if (pool.limitMs <= 0) return; if (auto* h = alive()) { juce::MemoryOutputStream o; o.writeDouble (r); o.writeInt (n); juce::MemoryBlock re; const int seq = pool.ask (h, kPrepare, id, o.getMemoryBlock(), info.name); if (pool.wait (seq, h, re, pool.patience())) absorb (re); } }
inline void Remote::reset() { if (auto* h = alive()) { Msg m; m.op = kReset; m.id = id; h->post (m); } }
inline void Remote::setCurrentProgram (int k) { sheet.program = k; if (auto* h = alive()) { juce::MemoryBlock re; const int seq = pool.ask (h, kProgram, id, {}, info.name, k); if (pool.wait (seq, h, re, pool.patience())) absorb (re); } }
inline bool Remote::isBusesLayoutSupported (const BusesLayout& l) const { auto* h = alive(); if (! h) return false; juce::MemoryOutputStream o; writeSets (o, l.inputBuses); writeSets (o, l.outputBuses); juce::MemoryBlock re; const int seq = pool.ask (h, kProbe, id, o.getMemoryBlock(), info.name); return pool.wait (seq, h, re, pool.patience()) && re.getSize() == 1 && re[0]; }
inline void Remote::processBlock (juce::AudioBuffer<float>& b, juce::MidiBuffer& m) {
    const int c = std::min (b.getNumChannels(), kMaxChannels), n = std::min (b.getNumSamples(), kMaxLen); ++calls;
    auto hush = [&] { b.clear(); fresh = true; numSets = 0; misses++; if (back == 0) back = calls + std::max (0, pool.backAfter); };
    auto* h = host.load (std::memory_order_acquire);
    if (! h || h->dead.load (std::memory_order_acquire)) {
        // Banc hors ligne : le retour a lieu à un bloc choisi, pas à la vitesse de la machine.
        if (pool.backAfter < 0 || off.load() || calls < (back ? back : calls + 1)) { hush(); return; }
        for (int k = 0; k < 20000 && ! off.load() && (! (h = host.load()) || h->dead.load()); ++k) usleep (1000);
        if (! h || h->dead.load()) { hush(); return; }
    } else if (fresh && pool.backAfter >= 0 && calls < back) { hush(); return; }
    // L'appel précédent n'a jamais répondu : tant qu'il occupe le plugin, on n'y revient pas.
    if (lateHost) { if (lateHost == h && h->r->lanes[lateLane].done.load (std::memory_order_acquire) != lateReq) { hush(); return; } lateHost->busy[lateLane].store (false); lateHost = nullptr; }
    static std::atomic<int> threads { 0 }; static thread_local int first = threads++; int k = -1;
    for (int q = 0; q < kLanes; ++q) { const int t = (first + q) % kLanes; if (! h->busy[t].load (std::memory_order_relaxed) && ! h->busy[t].exchange (true, std::memory_order_acquire)) { k = t; break; } }
    if (k < 0) { hush(); return; }
    auto& l = h->r->lanes[k]; l.id = id; l.chans = c; l.n = n; for (int q = 0; q < c; ++q) memcpy (l.audio[q], b.getReadPointer (q), sizeof (float) * (size_t) n);
    l.numSets = numSets; if (numSets) memcpy (l.sets, sets, sizeof (Lane::Set) * (size_t) numSets); numSets = 0;
    auto* own = dynamic_cast<Transport*> (getPlayHead()); auto& clock = own ? *own : gTransport; l.head = tlHead; l.bpm = clock.bpm; l.num = clock.num; l.den = clock.den; l.numMidi = 0; for (const auto e : m) if (l.numMidi < OP_POST && e.numBytes <= 3) { auto& o = l.midi[l.numMidi++]; o.at = e.samplePosition; for (int q = 0; q < 3; ++q) o.b[q] = q < e.numBytes ? e.data[q] : 0; }
    const uint64_t t0 = mach_absolute_time(), end = tlBudgetMs > 0 ? t0 + msToTicks (tlBudgetMs) : UINT64_MAX; h->since[k].store (t0);
    const uint32_t was = l.done.load (std::memory_order_relaxed), ask = l.req.load (std::memory_order_relaxed) + 1; l.req.store (ask, std::memory_order_release); wakeShared (l.req, kWait);
    for (int s = 0; s < 400 && l.done.load (std::memory_order_acquire) != ask; ++s) relax();
    while (l.done.load (std::memory_order_acquire) != ask) {
        const uint64_t t = mach_absolute_time(); if (h->dead.load() || t >= end) { lateHost = h; lateLane = k; lateReq = ask; hush(); return; }
        sleepShared (l.done, was, std::min<uint64_t> (end == UINT64_MAX ? 20000000ull : (uint64_t) (ticksToMs (end - t) * 1.0e6) + 1000, 20000000ull), kWait);
    }
    if (const double ms = ticksToMs (mach_absolute_time() - t0); ms > worstMs) { worstMs = ms; { const uint64_t t = mach_absolute_time(); worstIn = ticksToMs (l.out - l.in); worstGo = ticksToMs (l.in - std::min (l.in, t0)); worstBack = ticksToMs (t - l.out); } worstCall = calls; longs += ms > 3; } else longs += ms > 3;
    for (int q = 0; q < c; ++q) memcpy (b.getWritePointer (q), l.audio[q], sizeof (float) * (size_t) n);
    h->since[k].store (0); h->busy[k].store (false, std::memory_order_release); m.clear();
    if (fresh) { b.applyGainRamp (0, n, 0, 1); fresh = false; back = 0; }
}
// Une demande de fenêtre : la réponse dit sa taille et si elle dessine quelque chose. Hors du fil audio, qui continue de jouer.
static Editor::Report askEditor (Hosts& hs, Remote& r, bool on) {
    Editor::Report e; auto* h = r.host.load(); if (! h || h->dead.load()) return e; const int seq = hs.ask (h, kEditor, r.id, {}, r.info.name, on);
    juce::MemoryBlock b; if (hs.wait (seq, h, b)) memcpy (&e, b.getData(), std::min (sizeof e, b.getSize())); return e;
}
static int windowsOnScreen (pid_t pid) {
    int n = 0; if (CFArrayRef a = CGWindowListCopyWindowInfo (kCGWindowListOptionOnScreenOnly, kCGNullWindowID)) { for (NSDictionary* d in (NSArray*) a) n += [[d objectForKey: (NSString*) kCGWindowOwnerPID] intValue] == pid; CFRelease (a); } return n;
}
//   op-proto editeurs PROJET : la fenêtre de chaque plugin du projet, dans son hôte, sans rien montrer.
static int editors (juce::AudioPluginFormatManager& fm, Hosts& hs, const std::vector<PluginDef>& defs) {
    (void) fm;
    for (auto& d : defs) {
        juce::String err; auto p = hs.open (d, err); auto* r = dynamic_cast<Remote*> (p.get()); if (! r) { printf ("{\"name\":\"%s\",\"error\":\"%s\"}\n", d.name.toRawUTF8(), err.trim().toRawUTF8()); continue; }
        auto* h = r->host.load(); const auto e = askEditor (hs, *r, true); const int seen = windowsOnScreen (h->pid);
        // Un réglage bougé avec la fenêtre ouverte : le premier qui n'est pas le contournement, vers une valeur qu'il n'a pas.
        double ms = -1; const size_t before = [&] { std::lock_guard<std::mutex> g (hs.got); return hs.log.size(); }();
        for (int k = 0; k < std::min (6, r->info.params) && ms < 0; ++k) { hs.poke (*r, kTouch, k, 0.31f + 0.07f * (float) k); for (int q = 0; q < 200 && ms < 0; ++q) { usleep (1000); std::lock_guard<std::mutex> g (hs.got); if (hs.log.size() > before) ms = atof (hs.log.back().substr (hs.log.back().find ("\"ms\":") + 5).c_str()); } }
        const auto x = askEditor (hs, *r, false); (void) x;
        printf ("{\"name\":\"%s\",\"ok\":%d,\"w\":%d,\"h\":%d,\"colors\":%d,\"open_ms\":%.0f,\"touch_ms\":%.2f,\"params\":%d,\"window_visible\":%d,\"on_screen\":%d,\"alive\":%d}\n", r->info.name, e.ok, e.w, e.h, e.colors, e.ms, ms, r->info.params, e.shown, seen, (int) ! h->dead.load()); fflush (stdout);
    }
    return 0;
}
