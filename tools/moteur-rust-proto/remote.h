// Un plugin dans un autre processus, vu d'ici comme une instance ordinaire. Inclus par host.cpp.
//   op-proto pluginhost --shm=NOM --fd=N ...     (lancé par `Hosts`)
//
// Le bloc passe par une VOIE en mémoire partagée : un fil qui appelle en prend une, le fil de l'hôte qui la sert répond, sans latence ajoutée.
// Le reste (ouvrir, état, réglages touchés) passe par une paire de prises, jamais par le fil audio.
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
    Lane lanes[kLanes]; };

enum : int32_t { kOpen = 1, kClose, kSetState, kTouch, kEditor, kReply = 100, kTouched, kDirty };
struct Msg { int32_t op = 0, id = 0, seq = 0, a = 0; float v = 0; uint32_t size = 0; };
struct Info { int32_t ok = 0, ins = 0, outs = 0, mainIn = 0, mainOut = 0, latency = 0, params = 0; double tail = 0; char name[128] = {}, err[256] = {}; };
static bool readAll (int fd, void* p, size_t n) { for (auto* c = (char*) p; n > 0;) { const auto k = ::read (fd, c, n); if (k < 0 && errno == EINTR) continue; if (k <= 0) return false; c += k; n -= (size_t) k; } return true; }
static bool writeAll (int fd, const void* p, size_t n) { for (auto* c = (const char*) p; n > 0;) { const auto k = ::write (fd, c, n); if (k < 0 && errno == EINTR) continue; if (k <= 0) return false; c += k; n -= (size_t) k; } return true; }
static bool sendMsg (int fd, std::mutex& m, Msg h, const void* data = nullptr, size_t size = 0) { h.size = (uint32_t) size; std::lock_guard<std::mutex> g (m); return writeAll (fd, &h, sizeof h) && (size == 0 || writeAll (fd, data, size)); }

// ---------------------------------------------------------------- dans l'hôte
struct Editor;
struct Hosted : juce::AudioProcessorListener {
    std::unique_ptr<juce::AudioPluginInstance> p; std::shared_ptr<Editor> editor; int id = 0, latency = 0; std::unique_ptr<std::atomic<float>[]> ours; int num = 0; std::atomic<double> dirtyAt { 0 }; std::atomic<int> busy { 0 };
    std::function<void (int, float)> touched;
    // Un réglage qui bouge sans que nous l'ayons demandé vient de la fenêtre du plugin.
    void audioProcessorParameterChanged (juce::AudioProcessor*, int i, float v) override {
        if (i < 0 || i >= num) return; const float o = ours[(size_t) i].load(); if (! std::isnan (o) && std::abs (o - v) < 1.0e-4f) return;
        ours[(size_t) i].store (NAN); dirtyAt.store (ticksToMs (mach_absolute_time())); if (touched) touched (i, v);
    }
    void audioProcessorChanged (juce::AudioProcessor*, const ChangeDetails& d) override { if (d.programChanged || d.nonParameterStateChanged || d.latencyChanged) dirtyAt.store (ticksToMs (mach_absolute_time())); }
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
static std::unique_ptr<juce::AudioPluginInstance> openInstance (juce::AudioPluginFormatManager&, const PluginDef&, double sr, int block, juce::String& err);

static int pluginHost (std::map<std::string, std::string>& a) {
    const int sock = atoi (a["fd"].c_str()), block = atoi (a["block"].c_str()); const double sr = atof (a["sr"].c_str());
    const int fd = shm_open (a["shm"].c_str(), O_RDWR, 0600); if (fd < 0) return 2;
    auto* r = (PlugRegion*) mmap (nullptr, sizeof (PlugRegion), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close (fd); if (r == MAP_FAILED) return 2; gRegion = r;
    for (int s : { SIGSEGV, SIGBUS, SIGABRT, SIGILL, SIGFPE, SIGTRAP }) signal (s, onCrash);
    signal (SIGPIPE, SIG_IGN); gOffline = a["offline"] == "1"; gTransport.sr = sr;
    os_workgroup_t wg = nullptr;
    { mach_port_array_t ports = nullptr; mach_msg_type_number_t n = 0; if (mach_ports_lookup (mach_task_self(), &ports, &n) == KERN_SUCCESS && n > 0 && MACH_PORT_VALID (ports[0])) wg = os_workgroup_create_with_port ("op", ports[0]); }
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();
    juce::AudioPluginFormatManager fm; juce::addDefaultFormatsToManager (fm);      // avec leurs fenêtres : seul l'hôte en a
    static std::atomic<Hosted*> table[kInst]; std::mutex out; std::map<int, std::unique_ptr<Hosted>> all;
    std::vector<std::thread> pool;
    for (int k = 0; k < kLanes; ++k) pool.emplace_back ([&, k] {
        if (a["rt"] == "1") makeRealtime (std::min (1000.0 * block / sr, atof (a["wake"].c_str())));      // l'échéance promise au système : il s'autorise ce retard à chaque réveil, et une chaîne en compte des dizaines
        flushDenormals(); os_workgroup_join_token_s token; const bool joined = wg && os_workgroup_join (wg, &token) == 0;
        juce::MidiBuffer midi; midi.ensureSize (32768); auto& l = r->lanes[k]; uint32_t seen = l.req.load();
        while (! r->quit.load (std::memory_order_relaxed)) {
            if (l.req.load (std::memory_order_acquire) == seen) { waitChangeShared (l.req, seen, 200, kWait); continue; }
            seen = l.req.load (std::memory_order_acquire); tlHead = l.head; gTransport.bpm = l.bpm; gTransport.num = l.num; gTransport.den = l.den; auto* x = l.id >= 0 && l.id < kInst ? table[l.id].load (std::memory_order_acquire) : nullptr;
            float* ch[kMaxChannels]; for (int c = 0; c < kMaxChannels; ++c) ch[c] = l.audio[c];
            if (x) {
                x->busy.fetch_add (1); tlHosted = l.id;
                if (const int s = r->victim.load (std::memory_order_relaxed) == l.id ? r->how.load() : 0) { if (s == 1) *(volatile int*) 8 = 1; else if (s == 2) for (;;) usleep (1000); }      // les pannes du banc
                const auto& ps = x->p->getParameters();
                for (int i = 0; i < l.numSets; ++i) if (const int q = l.sets[i].index; q >= 0 && q < x->num) { x->ours[(size_t) q].store (l.sets[i].v); ps[q]->setValue (l.sets[i].v); }
                midi.clear(); for (int i = 0; i < l.numMidi; ++i) { const int hi = l.midi[i].b[0] & 0xf0; midi.addEvent (l.midi[i].b, hi == 0xc0 || hi == 0xd0 ? 2 : 3, (int) l.midi[i].at); }
                juce::AudioBuffer<float> b (ch, l.chans, l.n); const uint64_t t0 = mach_absolute_time(); x->p->processBlock (b, midi); l.in = t0; l.out = mach_absolute_time();
                tlHosted = -1; x->busy.fetch_sub (1);
            } else for (int c = 0; c < l.chans; ++c) memset (ch[c], 0, sizeof (float) * (size_t) l.n);
            l.done.store (seen, std::memory_order_release); wakeShared (l.done, kWait);
        }
        if (joined) os_workgroup_leave (wg, &token);
    });
    struct In { Msg m; juce::MemoryBlock data; }; std::mutex inLock; std::deque<In> todo; auto* loop = CFRunLoopGetCurrent();
    std::thread reader ([&] { for (;;) { In x; if (! readAll (sock, &x.m, sizeof x.m)) _exit (0); x.data.setSize (x.m.size); if (x.m.size && ! readAll (sock, x.data.getData(), x.m.size)) _exit (0); { std::lock_guard<std::mutex> g (inLock); todo.push_back (std::move (x)); } CFRunLoopWakeUp (loop); } });
    reader.detach();
    auto info = [&] (Hosted& h) { Info i; auto& p = *h.p; i.ok = 1; i.ins = p.getTotalNumInputChannels(); i.outs = p.getTotalNumOutputChannels(); i.mainIn = p.getMainBusNumInputChannels(); i.mainOut = p.getMainBusNumOutputChannels(); h.latency = i.latency = p.getLatencySamples(); i.params = h.num; i.tail = p.getTailLengthSeconds(); snprintf (i.name, sizeof i.name, "%s", p.getName().toRawUTF8()); return i; };
    while (! r->quit.load()) {
        CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.02, true); if (getppid() == 1) _exit (0);
        for (;;) {
            In x; { std::lock_guard<std::mutex> g (inLock); if (todo.empty()) break; x = std::move (todo.front()); todo.pop_front(); }
            auto it = all.find (x.m.id); auto* h = it == all.end() ? nullptr : it->second.get(); tlHosted = x.m.id; Msg re; re.op = kReply; re.id = x.m.id; re.seq = x.m.seq;
            if (x.m.op == kOpen) {
                juce::MemoryInputStream s (x.data, false); PluginDef d; d.identifier = s.readString(); d.name = s.readString(); d.layout = s.readString(); d.instrument = s.readBool(); d.hash = s.readInt(); d.oldHash = s.readInt(); d.program = s.readInt();
                juce::MemoryBlock st; const int bytes = s.readInt(); if (bytes > 0) s.readIntoMemoryBlock (st, bytes); d.bytes = &st;
                juce::String err; auto n = std::make_unique<Hosted>(); n->p = openInstance (fm, d, sr, block, err); Info i;
                if (n->p) {
                    n->id = x.m.id; n->num = n->p->getParameters().size(); n->ours.reset (new std::atomic<float>[(size_t) n->num + 1]); for (int q = 0; q < n->num; ++q) n->ours[(size_t) q].store (NAN);
                    for (int k = s.readInt(); k > 0; --k) { const int q = s.readInt(); const float v = s.readFloat(); if (q < n->num) { n->ours[(size_t) q].store (v); n->p->getParameters()[q]->setValue (v); } }
                    n->touched = [&, id = n->id] (int q, float v) { Msg m; m.op = kTouched; m.id = id; m.a = q; m.v = v; sendMsg (sock, out, m); };
                    n->p->addListener (n.get()); i = info (*n); table[x.m.id].store (n.get(), std::memory_order_release); all[x.m.id] = std::move (n);
                } else snprintf (i.err, sizeof i.err, "%s", err.toRawUTF8());
                sendMsg (sock, out, re, &i, sizeof i);
            } else if (x.m.op == kClose && h) {
                table[x.m.id].store (nullptr); while (h->busy.load()) usleep (200);
                h->editor.reset(); h->p->removeListener (h); all.erase (it);
            } else if (x.m.op == kSetState && h) {
                for (int q = 0; q < h->num; ++q) h->ours[(size_t) q].store (NAN);
                h->touched = nullptr; h->p->setStateInformation (x.data.getData(), (int) x.data.getSize()); h->dirtyAt.store (0);
                h->touched = [&, id = h->id] (int q, float v) { Msg m; m.op = kTouched; m.id = id; m.a = q; m.v = v; sendMsg (sock, out, m); };
                const auto i = info (*h); sendMsg (sock, out, re, &i, sizeof i);
            } else if (x.m.op == kEditor && h) {
                h->editor.reset(); Editor::Report e; if (x.m.a) { h->editor = std::make_shared<Editor>(); e = h->editor->open (*h->p); }
                sendMsg (sock, out, re, &e, sizeof e);
            } else if (x.m.op == kTouch && h) h->p->getParameters()[x.m.a]->setValueNotifyingHost (x.m.v);      // comme une main sur la fenêtre du plugin
            tlHosted = -1;
        }
        // Un réglage touché, 300 ms de calme : l'état entier remonte, c'est lui qui servira après un plantage.
        const double t = ticksToMs (mach_absolute_time());
        for (auto& [id, h] : all) if (const double at = h->dirtyAt.load(); at > 0 && t - at > 300) { h->dirtyAt.store (0); tlHosted = id; juce::MemoryBlock b; h->p->getStateInformation (b); Msg m; m.op = kDirty; m.id = id; m.a = h->p->getLatencySamples(); sendMsg (sock, out, m, b.getData(), b.getSize()); tlHosted = -1; }
    }
    _exit (0);      // les fils audio dorment, rien à sauver
}

// ---------------------------------------------------------------- ici
struct Hosts;
struct HostLink {
    std::string shm; bool unlinked = false; PlugRegion* r = nullptr; pid_t pid = -1; int sock = -1, index = 0; bool alone = false; std::atomic<bool> dead { false }, gone { false }; std::mutex out; std::atomic<bool> busy[kLanes] {}; std::atomic<uint64_t> since[kLanes] {}; std::atomic<int> asking { 0 }, load { 0 }; std::thread reader;
};
static thread_local double tlBudgetMs = 0;      // 0 : on attend la réponse, sans limite (rendu)
struct Remote : juce::AudioPluginInstance {
    struct Knob : juce::AudioPluginInstance::HostedParameter {
        Remote& r; int i; std::atomic<float> v { NAN }; Knob (Remote& x, int k) : r (x), i (k) {}
        float getValue() const override { const float x = v.load(); return std::isnan (x) ? 0 : x; } float getDefaultValue() const override { return 0; }
        void setValue (float x) override { v.store (x, std::memory_order_relaxed); if (r.numSets < kSets) r.sets[r.numSets++] = { i, x }; }
        juce::String getName (int) const override { return juce::String (i); } juce::String getLabel() const override { return {}; } juce::String getParameterID() const override { return juce::String (i); } float getValueForText (const juce::String&) const override { return 0; }
    };
    Hosts& pool; PluginDef def; int id; Info info; std::vector<Knob*> knobs; std::atomic<HostLink*> host { nullptr }; std::mutex stateLock; juce::MemoryBlock state; int crashes = 0; std::atomic<int> touches { 0 }; std::atomic<double> pokedMs { 0 };
    Lane::Set sets[kSets]; int numSets = 0; HostLink* lateHost = nullptr; int lateLane = -1; uint32_t lateReq = 0; bool fresh = false; std::atomic<long> misses { 0 }; long calls = 0, back = 0; double worstMs = 0, worstIn = 0, worstGo = 0, worstBack = 0; long worstCall = 0, longs = 0;      // le pire aller-retour, et la part passée dans le plugin
    static BusesProperties buses (const Info& i) {
        BusesProperties b; auto put = [&] (bool in, int main, int all) { if (main > 0) b.addBus (in, "m", juce::AudioChannelSet::canonicalChannelSet (main), true); if (all > main) b.addBus (in, "s", juce::AudioChannelSet::canonicalChannelSet (all - main), true); };
        put (true, i.mainIn, i.ins); put (false, i.mainOut, i.outs); return b;
    }
    Remote (Hosts& h, const PluginDef& d, int k, const Info& i, HostLink* l) : juce::AudioPluginInstance (buses (i)), pool (h), def (d), id (k), info (i), host (l) {
        def.bytes = nullptr; if (def.state.isNotEmpty()) state.fromBase64Encoding (def.state);
        for (int q = 0; q < i.params; ++q) { auto p = std::make_unique<Knob> (*this, q); knobs.push_back (p.get()); addHostedParameter (std::move (p)); }
        setLatencySamples (i.latency);
    }
    ~Remote() override;
    void processBlock (juce::AudioBuffer<float>&, juce::MidiBuffer&) override;
    void setStateInformation (const void*, int) override;
    void getStateInformation (juce::MemoryBlock& b) override { std::lock_guard<std::mutex> g (stateLock); b = state; }
    const juce::String getName() const override { return info.name; } void prepareToPlay (double, int) override {} void releaseResources() override {} double getTailLengthSeconds() const override { return info.tail; }
    bool acceptsMidi() const override { return true; } bool producesMidi() const override { return false; } juce::AudioProcessorEditor* createEditor() override { return nullptr; } bool hasEditor() const override { return false; }
    int getNumPrograms() override { return 1; } int getCurrentProgram() override { return 0; } void setCurrentProgram (int) override {} const juce::String getProgramName (int) override { return {}; } void changeProgramName (int, const juce::String&) override {}
    void fillInPluginDescription (juce::PluginDescription& d) const override { d.name = info.name; }
    void lower (int l) { info.latency = l; setLatencySamples (l); }
};

// Les hôtes. Les instances d'une même sorte vont ensemble : certains plugins se parlent (Pro-Q 4). Le coupable d'un plantage part seul dans le sien.
struct Hosts {
    std::string exe; int count; double sr; int block; bool rt; mach_port_t port; double hangMs; double wakeMs = 1;
    std::vector<std::unique_ptr<HostLink>> hosts;      // jamais raccourcie : le fil audio garde des pointeurs
    std::map<std::string, HostLink*> home; std::map<int, Remote*> remotes; std::mutex lock; int ids = 0, seqs = 0, made = 0;
    std::mutex got; std::condition_variable cv; std::map<int, juce::MemoryBlock> replies; std::map<juce::String, std::deque<std::tuple<int, int, HostLink*>>> ahead;
    std::atomic<bool> quit { false }; std::thread watch; std::vector<std::string> log; int backAfter = -1;      // backAfter : banc hors ligne, silences avant le retour
    std::atomic<HostLink*> table[256] {};

    Hosts (std::string e, int n, double s, int b, bool r, mach_port_t p, double hang) : exe (std::move (e)), count (n), sr (s), block (b), rt (r), port (p), hangMs (hang) { signal (SIGPIPE, SIG_IGN); hosts.reserve (256); watch = std::thread ([this] { survey(); }); }
    ~Hosts() {
        quit.store (true); watch.join();
        for (auto& h : hosts) { h->r->quit.store (1); shutdown (h->sock, SHUT_RDWR); int st; if (! h->gone.load()) { kill (h->pid, SIGKILL); waitpid (h->pid, &st, 0); } if (h->reader.joinable()) h->reader.join(); close (h->sock); shm_unlink (h->shm.c_str()); munmap (h->r, sizeof (PlugRegion)); }
    }
    void say (const std::string& s) { std::lock_guard<std::mutex> g (got); log.push_back (s); }
    HostLink* spawn (bool alone) {          // `lock` tenu
        auto h = std::make_unique<HostLink>(); h->index = made++; h->alone = alone; h->shm = "/opr." + std::to_string (getpid()) + "." + std::to_string (h->index);
        const int fd = shm_open (h->shm.c_str(), O_RDWR | O_CREAT | O_EXCL, 0600); if (fd < 0 || ftruncate (fd, sizeof (PlugRegion)) != 0) return nullptr;
        void* m = mmap (nullptr, sizeof (PlugRegion), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0); close (fd); if (m == MAP_FAILED) return nullptr;
        h->r = new (m) PlugRegion; int sv[2]; if (socketpair (AF_UNIX, SOCK_STREAM, 0, sv) != 0) return nullptr; h->sock = sv[0]; fcntl (sv[0], F_SETFD, FD_CLOEXEC);
        for (int s : sv) { int big = 1 << 20; setsockopt (s, SOL_SOCKET, SO_SNDBUF, &big, sizeof big); setsockopt (s, SOL_SOCKET, SO_RCVBUF, &big, sizeof big); }
        std::vector<std::string> v = { exe, "pluginhost", "--shm=" + h->shm, "--fd=" + std::to_string (sv[1]), "--block=" + std::to_string (block), "--sr=" + std::to_string (sr), std::string ("--rt=") + (rt ? "1" : "0"), "--wake=" + std::to_string (wakeMs), std::string ("--offline=") + (gOffline ? "1" : "0") };
        std::vector<char*> av; for (auto& s : v) av.push_back (s.data()); av.push_back (nullptr);
        if (port != MACH_PORT_NULL) mach_ports_register (mach_task_self(), &port, 1);
        if (posix_spawn (&h->pid, exe.c_str(), nullptr, nullptr, av.data(), environ) != 0) return nullptr;
        close (sv[1]); auto* q = h.get(); h->reader = std::thread ([this, q] { listen (q); }); hosts.push_back (std::move (h)); if (q->index < 256) table[q->index].store (q); return q;
    }
    void listen (HostLink* h) {
        for (Msg m; readAll (h->sock, &m, sizeof m);) {
            juce::MemoryBlock b (m.size); if (m.size && ! readAll (h->sock, b.getData(), m.size)) return;
            if (! h->unlinked) { h->unlinked = true; shm_unlink (h->shm.c_str()); }      // il l'a ouverte : le nom ne sert plus, et rien ne reste même après un kill -9
            if (m.op == kReply) { std::lock_guard<std::mutex> g (got); replies[m.seq] = std::move (b); cv.notify_all(); continue; }
            std::lock_guard<std::mutex> g (lock); auto it = remotes.find (m.id); if (it == remotes.end()) continue; auto& r = *it->second;
            if (m.op == kTouched) { if (m.a < (int) r.knobs.size()) r.knobs[(size_t) m.a]->v.store (m.v); r.touches++; if (const double t = r.pokedMs.exchange (0); t > 0) say ("{\"touched\":" + std::to_string (m.a) + ",\"ms\":" + std::to_string (ticksToMs (mach_absolute_time()) - t) + "}"); }
            else if (m.op == kDirty) { std::lock_guard<std::mutex> s (r.stateLock); r.state = std::move (b); }
        }
    }
    bool wait (int seq, HostLink* h, juce::MemoryBlock& out) { h->asking++; std::unique_lock<std::mutex> g (got); for (;;) { if (auto it = replies.find (seq); it != replies.end()) { out = std::move (it->second); replies.erase (it); h->asking--; return true; } if (h->gone.load()) { h->asking--; return false; } cv.wait_for (g, std::chrono::milliseconds (50)); } }
    static juce::MemoryBlock pack (const PluginDef& d, const juce::MemoryBlock& st, const std::vector<std::pair<int, float>>& vals) {
        juce::MemoryOutputStream o; o.writeString (d.identifier); o.writeString (d.name); o.writeString (d.layout); o.writeBool (d.instrument); o.writeInt (d.hash); o.writeInt (d.oldHash); o.writeInt (d.program); o.writeInt ((int) st.getSize()); o.write (st.getData(), st.getSize());
        o.writeInt ((int) vals.size()); for (auto& [i, v] : vals) { o.writeInt (i); o.writeFloat (v); } return o.getMemoryBlock();
    }
    int ask (HostLink* h, int op, int id, const juce::MemoryBlock& b) { Msg m; m.op = op; m.id = id; { std::lock_guard<std::mutex> g (got); m.seq = ++seqs; } sendMsg (h->sock, h->out, m, b.getData(), b.getSize()); return m.seq; }
    HostLink* place (const PluginDef& d) {          // `lock` tenu
        auto& h = home[d.identifier.toStdString()]; if (h && ! h->dead.load()) return h;
        std::vector<HostLink*> v; for (auto& x : hosts) if (! x->alone && ! x->dead.load()) v.push_back (x.get());
        if ((int) v.size() < count) return h = spawn (false);
        return h = *std::min_element (v.begin(), v.end(), [] (auto* a, auto* b) { return a->load.load() < b->load.load(); });
    }
    static juce::String key (const PluginDef& d) { return d.uid + "|" + d.identifier + "|" + juce::String (d.state.hashCode64()); }
    // Tout demander d'abord : les hôtes ouvrent leurs plugins en même temps.
    void prefetch (const std::vector<PluginDef>& defs, const std::function<bool (const PluginDef&)>& want) { for (auto& d : defs) if (want (d)) ahead[key (d)].push_back (begin (d)); }
    std::tuple<int, int, HostLink*> begin (const PluginDef& d) {
        std::lock_guard<std::mutex> g (lock); auto* h = place (d); const int id = ids++ % kInst; if (! h) return { -1, id, nullptr }; h->load++;
        juce::MemoryBlock st; if (d.state.isNotEmpty()) st.fromBase64Encoding (d.state); return { ask (h, kOpen, id, pack (d, st, {})), id, h };
    }
    std::unique_ptr<juce::AudioPluginInstance> open (const PluginDef& d, juce::String& err) {
        std::tuple<int, int, HostLink*> t; if (auto& q = ahead[key (d)]; ! q.empty()) { t = q.front(); q.pop_front(); } else t = begin (d);
        auto [seq, id, h] = t; if (! h) { err = "pas d'hôte"; return nullptr; } juce::MemoryBlock b; Info i;
        if (! wait (seq, h, b)) {          // il a planté en s'ouvrant : une seconde chance, seul
            { std::lock_guard<std::mutex> g (lock); h = spawn (true); juce::MemoryBlock st; if (d.state.isNotEmpty()) st.fromBase64Encoding (d.state); seq = h ? ask (h, kOpen, id, pack (d, st, {})) : -1; }
            if (! h || ! wait (seq, h, b)) { err = "plante à l'ouverture"; return nullptr; }
        }
        memcpy (&i, b.getData(), std::min (sizeof i, b.getSize())); if (! i.ok) { err = i.err; return nullptr; }
        auto r = std::make_unique<Remote> (*this, d, id, i, h); std::lock_guard<std::mutex> g (lock); remotes[id] = r.get(); return r;
    }
    // ---------------- le banc : pannes et gestes sur la fenêtre d'un plugin
    void killHost (int k) { std::lock_guard<std::mutex> g (lock); int i = 0; for (auto& h : hosts) if (! h->gone.load() && i++ == k) { h->dead.store (true); kill (h->pid, SIGKILL); return; } }
    void sabotage (Remote& r, int how) { if (auto* h = r.host.load()) { h->r->how.store (how); h->r->victim.store (r.id); } }
    void poke (Remote& r, int op, int a, float v) { if (auto* h = r.host.load()) { r.pokedMs.store (ticksToMs (mach_absolute_time())); Msg m; m.op = op; m.id = r.id; m.a = a; m.v = v; sendMsg (h->sock, h->out, m); } }
    double cpu() { double t = 0; std::lock_guard<std::mutex> g (lock); for (auto& h : hosts) if (! h->gone.load()) t += cpuOf (h->pid); return t; }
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
        }
    }
    void revive (HostLink* h, uint64_t t0) {
        h->dead.store (true); h->gone.store (true); for (auto& l : h->r->lanes) wakeShared (l.done, kWait); cv.notify_all();
        const int bad = h->r->culprit.load(); struct Job { int id, seq; HostLink* h; }; std::vector<Job> jobs; std::string name; int n = 0;
        { std::lock_guard<std::mutex> g (lock); shm_unlink (h->shm.c_str()); HostLink* next = nullptr;
          for (auto& [k, x] : home) if (x == h) x = nullptr;
          for (auto& [id, r] : remotes) if (r->host.load() == h) {
              ++n; HostLink* to = nullptr;
              if (id == bad) { name = r->info.name; if (++r->crashes >= 3) { r->host.store (nullptr); say ("{\"given_up\":\"" + name + "\"}"); continue; } to = spawn (true); }
              else { if (! next) next = spawn (h->alone); to = next; if (to && ! h->alone) home[r->def.identifier.toStdString()] = to; }
              if (! to) continue; to->load++; juce::MemoryBlock st; r->getStateInformation (st); std::vector<std::pair<int, float>> vals; for (auto* k : r->knobs) if (const float v = k->v.load(); ! std::isnan (v)) vals.push_back ({ k->i, v });
              jobs.push_back ({ id, ask (to, kOpen, id, pack (r->def, st, vals)), to });
          } }
        for (auto& j : jobs) { juce::MemoryBlock b; Info i; if (! wait (j.seq, j.h, b)) continue; memcpy (&i, b.getData(), std::min (sizeof i, b.getSize())); std::lock_guard<std::mutex> g (lock); if (auto it = remotes.find (j.id); it == remotes.end()) { Msg m; m.op = kClose; m.id = j.id; sendMsg (j.h->sock, j.h->out, m); } else if (i.ok) it->second->host.store (j.h, std::memory_order_release); }
        say ("{\"died\":" + std::to_string (h->index) + ",\"instances\":" + std::to_string (n) + ",\"culprit\":\"" + name + "\",\"back_ms\":" + std::to_string (ticksToMs (mach_absolute_time() - t0)) + "}");
    }
};
inline Remote::~Remote() { std::lock_guard<std::mutex> g (pool.lock); pool.remotes.erase (id); if (auto* h = host.load(); h && ! h->dead.load()) { h->load--; Msg m; m.op = kClose; m.id = id; sendMsg (h->sock, h->out, m); } }
inline void Remote::setStateInformation (const void* p, int n) {
    juce::MemoryBlock b (p, (size_t) n), re; { std::lock_guard<std::mutex> g (stateLock); state = b; } for (auto* k : knobs) k->v.store (NAN);
    auto* h = host.load(); if (! h || h->dead.load()) return; const int seq = pool.ask (h, kSetState, id, b); if (pool.wait (seq, h, re)) { Info i; memcpy (&i, re.getData(), std::min (sizeof i, re.getSize())); if (i.ok) { info = i; setLatencySamples (i.latency); } }
}
inline void Remote::processBlock (juce::AudioBuffer<float>& b, juce::MidiBuffer& m) {
    const int c = std::min (b.getNumChannels(), kMaxChannels), n = std::min (b.getNumSamples(), kMaxLen); ++calls;
    auto hush = [&] { b.clear(); fresh = true; numSets = 0; misses++; if (back == 0) back = calls + std::max (0, pool.backAfter); };
    auto* h = host.load (std::memory_order_acquire);
    if (! h || h->dead.load (std::memory_order_acquire)) {
        // Banc hors ligne : le retour a lieu à un bloc choisi, pas à la vitesse de la machine.
        if (pool.backAfter < 0 || crashes >= 3 || calls < (back ? back : calls + 1)) { hush(); return; }
        for (int k = 0; k < 20000 && (! (h = host.load()) || h->dead.load()); ++k) usleep (1000);
        if (! h || h->dead.load()) { hush(); return; }
    } else if (fresh && pool.backAfter >= 0 && calls < back) { hush(); return; }
    // L'appel précédent n'a jamais répondu : tant qu'il occupe le plugin, on n'y revient pas.
    if (lateHost) { if (lateHost == h && h->r->lanes[lateLane].done.load (std::memory_order_acquire) != lateReq) { hush(); return; } lateHost->busy[lateLane].store (false); lateHost = nullptr; }
    static std::atomic<int> threads { 0 }; static thread_local int first = threads++; int k = -1;
    for (int q = 0; q < kLanes; ++q) { const int t = (first + q) % kLanes; if (! h->busy[t].load (std::memory_order_relaxed) && ! h->busy[t].exchange (true, std::memory_order_acquire)) { k = t; break; } }
    if (k < 0) { hush(); return; }
    auto& l = h->r->lanes[k]; l.id = id; l.chans = c; l.n = n; for (int q = 0; q < c; ++q) memcpy (l.audio[q], b.getReadPointer (q), sizeof (float) * (size_t) n);
    l.numSets = numSets; if (numSets) memcpy (l.sets, sets, sizeof (Lane::Set) * (size_t) numSets); numSets = 0;
    l.head = tlHead; l.bpm = gTransport.bpm; l.num = gTransport.num; l.den = gTransport.den; l.numMidi = 0; for (const auto e : m) if (l.numMidi < OP_POST && e.numBytes <= 3) { auto& o = l.midi[l.numMidi++]; o.at = e.samplePosition; for (int q = 0; q < 3; ++q) o.b[q] = q < e.numBytes ? e.data[q] : 0; }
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
    Editor::Report e; auto* h = r.host.load(); if (! h || h->dead.load()) return e; Msg m; m.op = kEditor; m.id = r.id; m.a = on; { std::lock_guard<std::mutex> g (hs.got); m.seq = ++hs.seqs; }
    sendMsg (h->sock, h->out, m); juce::MemoryBlock b; if (hs.wait (m.seq, h, b)) memcpy (&e, b.getData(), std::min (sizeof e, b.getSize())); return e;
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
