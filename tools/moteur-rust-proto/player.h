// Le moteur dans l'app : une `Session` (session.h), son fil, et la file des gestes de transport. Inclus par OBJRustEngine.mm, après host.cpp.
// Fils : `open` et le transport sur le fil principal ; `read` sur un fil de fond ; `drive` est le fil de la session ; `callback` celui de la carte.
#pragma once
#include <functional>

// Ce qui se décide avant de jouer : « Latence complexe », la latence des entrées (0 : celle de la carte), les paires ouvertes sur la carte.
struct Setup { bool complex = false; int inputs = 0, pairs = 1; bool operator== (const Setup& o) const { return complex == o.complex && (complex ? inputs == o.inputs : true) && pairs == o.pairs; } };
struct Player {
    enum Verb { kSeek, kPlay, kStop, kLoop, kPunch, kCut };      // kPunch : la prise part sans toucher au transport ; kCut : elle finit
    struct Cmd { Verb verb; int64_t time = 0, a = 0, b = 0; };
    const double sr; const int H; const Setup setup; const int B, S;      // H : le bloc de la carte ; B : celui de l'écoute ; S : le plus grand de la session
    Session x; Front card; std::shared_ptr<Doc> last;                      // last : le dernier état raccordé
    std::mutex lock; std::deque<Cmd> cmds; std::shared_ptr<Doc> first;
    std::atomic<bool> quit { false }, ready { false }, hurry { false }; std::atomic<uint32_t> tick { 0 };
    uint64_t posted = 0; std::atomic<uint64_t> done { 0 }; std::atomic<int64_t> landed { INT64_MIN };      // le dernier geste, et l'horloge où il s'entend
    bool playing = false; int64_t want = 0, loopIn = 0, loopOut = 0;                           // fil principal : ce que la main a demandé
    std::atomic<long> oddBlocks { 0 }, late { 0 }, blocks { 0 }; uint64_t lastAt = 0;
    std::thread driver;
    // Un lecteur qui en remplace un autre sur la même carte : l'ancien se tait en 5 ms (`hush`), le neuf monte en 5 ms quand la lecture est vraiment repartie (`soft`).
    std::atomic<bool> hush { false }, hushed { false }, soft { false }; float level = 1;
    void veil (int64_t at, float* const* out, int m) {
        const bool down = hush.load (std::memory_order_relaxed), wait = soft.load (std::memory_order_relaxed) && (! ready.load() || done.load() == 0 || at < landed.load()); if (wait) level = 0; if (! down && level >= 1) return;
        const float d = (float) (1.0 / (0.005 * sr)); for (int i = 0; i < H; ++i) { if (down) level = std::max (0.0f, level - d); else if (! wait) level = std::min (1.0f, level + d); for (int k = 0; k < m; ++k) out[k][i] *= level; }
        if (down && level <= 0) hushed.store (true);
    }

    // Le bloc de la session : 512, ou le plus petit multiple du bloc de la carte qui l'atteint.
    // Le moteur compte ses blocs jusqu'à 4096 : une carte qui en rend de plus gros est servie en plusieurs fois (`callback`).
    static int block (int h) { int k = 1; while (h / k > kMaxLen || h % k) ++k; return h / k; }
    static int sessionBlock (int h) { return h >= 512 ? h : (512 + h - 1) / h * h; }
    Player (double rate, int h, juce::AudioPluginFormatManager& fm, Setup u = {}) : sr (rate), H (h), setup (u), B (Front::blockOf (h, u.complex ? u.inputs : 0)), S (u.complex ? Front::latencyOf (B, kMost) : sessionBlock (h)), x (rate, B, S, false, 6), card (set (x, u), h, u.complex ? u.inputs : 0) {
        x.formats = &fm; x.paced = true; line.periodMs = 1000.0 * B / sr; line.rt = true; patient (line, 0.6 * line.periodMs); card.begin = [this] { threadStart (&line, -1); }; card.end = [this] { threadStop (&line, -1); }; x.nudge = [this] { wake(); }; x.hire();
        card.start ([this] (int64_t c) { if (x.passBlock (c) || hurry.load()) wake(); }); driver = std::thread ([this] { run(); });
    }
    static Session& set (Session& x, const Setup& u) { x.complex = u.complex; x.pairs = std::max (1, u.pairs); return x; }
    Ctx line;
    // Un fil qui appelle un plugin isolé ne l'attend pas au-delà de son bloc.
    static void patient (Ctx& c, double ms) { if (gAway) { c.wakeMs = gAway->wakeMs; c.budgetMs = ms; } }
    // La carte ne nous appelle plus.
    ~Player() { halt(); last.reset(); first.reset(); x.newest.reset(); x.doc.reset(); }
    void halt() { quit.store (true); wake(); if (driver.joinable()) driver.join(); card.stop(); x.dismiss(); }                 // après lui, plus personne ne joue ses plugins
    void wake() { tick.fetch_add (1); wakeShared (tick, kWait); }

    // ---- fil de fond
    std::shared_ptr<Doc> read (const juce::var& json, const juce::File& folder, const std::map<juce::String, juce::XmlElement>& living) {
        auto D = x.read (json, folder, &living);
        sweep(); return D;
    }
    // Un son que plus aucun document ne joue s'en va, et son fichier se referme : un disque ouvert ne s'éjecte pas.
    void sweep() { for (auto it = x.sounds.begin(); it != x.sounds.end();) it = it->second.use_count() == 1 ? x.sounds.erase (it) : std::next (it); }
    // ---- fil principal
    void open (const std::shared_ptr<Doc>& D) {
        x.fit (D, last); const bool one = last == nullptr; last = D;
        { std::lock_guard<std::mutex> g (one ? lock : x.wantLock); if (one) first = D; else x.ready.push_back (D); }
        wake();
    }
    void post (Cmd c) { { std::lock_guard<std::mutex> g (lock); cmds.push_back (c); } if (c.verb < kLoop) ++posted; wake(); }
    int64_t samples (double s) const { return std::llround (s * sr); }
    int64_t head() const { return done.load (std::memory_order_acquire) != posted || card.heard() < landed.load() ? want : op_map_time (x.map, card.heard(), nullptr); }
    void play (bool taking = false) { if (playing) { if (taking) post ({ kPunch }); return; } want = head(); playing = true; post ({ kPlay, want, taking }); }
    void stop() { if (! playing) return; want = head(); playing = false; post ({ kStop }); }
    void seek (int64_t t) { want = t; post ({ kSeek, t }); }
    bool loop (int64_t a, int64_t b) { const bool on = b > a && head() < b; loopIn = on ? a : 0; loopOut = on ? b : 0; post ({ kLoop, 0, loopIn, loopOut }); return on; }

    // Ce que `perf.audio_probe` raconte de la session. C'est son fil qui l'écrit : lui seul sait quand une paire de graphes s'en va.
    struct Probe { std::atomic<long> missed { 0 }, edits { 0 }, resets { 0 }; std::atomic<int64_t> preroll { 0 }; std::atomic<double> serveMs { 0 }, worstServe { 0 }; } probe;
    void tell() { probe.missed.store (x.missed()); probe.edits.store (x.edits); probe.preroll.store (x.preroll()); probe.serveMs.store (x.serveMs()); probe.worstServe.store (x.worstServe()); probe.resets.store (x.resets); }

    // ---- fil de la session
    void exec (const Cmd& c) {
        if (c.verb == kLoop) { x.loop (c.a, c.b); return; }
        if (c.verb == kPunch) { if (x.seg.playing) begin (card.heard()); else begin (x.cue (-1, true)); return; }
        if (c.verb == kCut) { const int64_t at = std::max (card.heard(), c0.load()); if (x.run.rec) x.stopRec (at); c1.store (at); return; }
        // À l'arrêt, un déplacement ne refait rien entendre ; la boucle, elle, reste celle du dernier segment.
        const int64_t at = x.cue (c.verb == kStop ? -1 : c.time, c.verb == kPlay || (c.verb == kSeek && x.seg.playing));
        if (c.verb == kPlay && recording.load() == 1) { from.store (at); recording.store (2); }
        if (c.verb == kPlay && c.a) begin (at);
        landed.store (at); done.fetch_add (1, std::memory_order_release);
    }
    bool take (Cmd& c) { std::lock_guard<std::mutex> g (lock); if (cmds.empty()) return false; c = cmds.front(); cmds.pop_front(); return true; }
    bool idle() { std::lock_guard<std::mutex> g (lock); return cmds.empty(); }
    // Un départ dont les sons ne sont pas encore lus attend un peu ; ce qui joue continue.
    bool warm() { Cmd c; { std::lock_guard<std::mutex> g (lock); if (cmds.empty()) return true; c = cmds.front(); } if (c.verb != kPlay && (c.verb != kSeek || ! x.seg.playing)) return true; return x.warm (x.cold (c.time)); }
    // Le début et la fin d'une prise en cours de lecture ne touchent pas aux graphes : une bascule, longue sur un grand bloc, ne les retarde pas.
    bool brief() { std::lock_guard<std::mutex> g (lock); return ! cmds.empty() && (cmds.front().verb == kCut || (cmds.front().verb == kPunch && x.seg.playing)); }
    void drive() { x.collect(); for (Cmd c; x.busy() && brief() && take (c);) exec (c); for (Cmd c; ! x.busy() && warm() && take (c);) { exec (c); x.toggle(); } x.drive (&quit); x.log.clear(); x.maps.clear(); hurry.store (x.busy() || x.coldSince > 0); tell(); }
    void run() {
        Ctx mine; mine.periodMs = 1000.0 * B / sr; mine.rt = true; patient (mine, 1000.0 * S / sr); threadStart (&mine, -1); setRole (0);
        while (! quit.load()) {
            const uint32_t t = tick.load();
            if (! x.pair) {
                std::shared_ptr<Doc> D; { std::lock_guard<std::mutex> g (lock); D = std::move (first); first.reset(); }
                if (D) { x.doc = D; x.begin(); x.first (x.build (D, {})); x.cold (x.seg.time); x.serve (&quit); ready.store (true); }
            }
            if (x.pair) drive();
            if (! x.pair || ((x.threaded || x.settled()) && (x.busy() || x.coldSince > 0 || idle()))) waitChangeShared (tick, t, 0, kWait);
        }
        ready.store (false); threadStop (&mine, -1);
    }

    // ---- la prise. `c0`, `c1` : son départ et sa fin, à l'horloge ; INT64_MIN tant qu'ils ne sont pas posés.
    std::atomic<int64_t> c0 { INT64_MIN }, c1 { INT64_MIN };
    void begin (int64_t at) { if (x.run.rec) { x.run.c0 = at; op_rec_start (x.run.rec, at); } c0.store (at); }
    // Fil principal, sans prise en cours. Faux : un fichier refusé (ils sont alors tous repris).
    bool arm (const std::vector<Take>& takes) {
        c0.store (INT64_MIN); c1.store (INT64_MIN); x.run = {}; x.run.takes = takes; if (takes.empty()) return true;
        std::vector<const char*> p; std::vector<int32_t> f, n; for (auto& t : x.run.takes) { p.push_back (t.path.c_str()); f.push_back (t.first); n.push_back (t.count); }
        x.run.rec = op_rec_open (p.data(), f.data(), n.data(), (int) p.size(), sr, 10, x.delay); if (! x.run.rec) return false;
        x.rec.store (x.run.rec); return true;
    }
    int recStatus() const { return x.run.rec ? op_rec_status (x.run.rec) : 0; }
    // Fil principal, après kCut : attend ce qui est encore en route dans la carte, puis ferme. Une carte qui n'appelle plus ne fait pas attendre.
    std::vector<int64_t> closeRec (const std::function<int64_t()>& place = {}) {
        int64_t seen = x.now.load(); double since = juce::Time::getMillisecondCounterHiRes();
        auto wait = [&] (auto&& ok) { while (! ok()) { juce::Thread::sleep (1); const double t = juce::Time::getMillisecondCounterHiRes(); if (const int64_t c = x.now.load(); c != seen) { seen = c; since = t; } else if (t - since > 250) return false; } return true; };
        const double asked = since; wait ([&] { return c1.load() != INT64_MIN || juce::Time::getMillisecondCounterHiRes() - asked > 5000; });      // jamais commencée : l'app ne reste pas prise
        std::vector<int64_t> fr (x.run.takes.size(), 0), lost (fr); if (! x.run.rec) return fr;
        if (c1.load() == INT64_MIN) op_rec_stop (x.run.rec, seen);
        wait ([&] { return recStatus() != 0; }); x.rec.store (nullptr);
        const int64_t at = x.now.load(); wait ([&] { return x.now.load() >= at + 2 * B; });           // un rappel en cours la tenait peut-être encore
        if (place) op_rec_place (x.run.rec, place());                                                 // sur la timeline : la référence BWAV
        op_rec_close (x.run.rec, fr.data(), lost.data()); x.run.rec = nullptr; return fr;
    }
    void listen (std::vector<Listen> w) { { std::lock_guard<std::mutex> g (x.wantLock); x.want = std::move (w); } x.stated.store (true); x.unsettled.store (true); wake(); }

    // ---- fil de la carte. `in` : par canal de la carte, nul = pas ouvert.
    // `out` : deux par paire ouverte. Une carte sans deuxième canal reçoit tout sur le premier : à l'appelant d'y veiller.
    static constexpr int kIn = Front::kIn;
    void callback (const float* const* in, float* const* out, int n) {
        const uint64_t t = mach_absolute_time(); if (lastAt && t - lastAt > msToTicks (1500.0 * n / sr)) late.fetch_add (1); lastAt = t; blocks.fetch_add (1); x.stamp (t, card.card());
        if (n % H) oddBlocks.fetch_add (1); const int m = 2 * x.pairs;
        if (! ready.load() || n % H) { for (int k = 0; k < m; ++k) memset (out[k], 0, sizeof (float) * (size_t) n); return; }
        static thread_local bool set = false; if (! set) { set = true; static Ctx mine; threadStart (&mine, -1); }
        const float* from[kIn]; float* to[2 * kIn];
        for (int k = 0; k < n; k += H) {
            const int64_t c = card.card(); for (int i = 0; i < kIn; ++i) from[i] = in && in[i] ? in[i] + k : nullptr; for (int i = 0; i < m; ++i) to[i] = out[i] + k;
            card.callback (from, to); veil (c - card.D, to, m); keep (c - card.D, to[2 * tapePair], to[2 * tapePair + 1]);
        }
    }

    // ---- la preuve : ce qui sort, à partir du prochain départ (diagnostic, rien n'est réservé sans elle)
    std::vector<float> tape; int tapePair = 0; std::atomic<int> recording { 0 }; std::atomic<int64_t> from { 0 }, kept { 0 };
    void record (double seconds) { recording.store (0); juce::Thread::sleep (50); tape.assign ((size_t) (seconds * sr) * 2, 0.0f); kept.store (0); recording.store (1); }
    void keep (int64_t c, const float* l, const float* r) {
        if (recording.load() != 2) return; const int64_t a = from.load();
        for (int i = 0; i < H; ++i) { const int64_t k = c + i - a; if (k < 0 || (size_t) (2 * k + 1) >= tape.size()) continue; tape[(size_t) (2 * k)] = l[i]; tape[(size_t) (2 * k + 1)] = r[i]; kept.store (k + 1); }
    }
    bool dump (const char* path) const { FILE* f = fopen (path, "wb"); if (! f) return false; const size_t n = (size_t) kept.load() * 2; const bool ok = fwrite (tape.data(), sizeof (float), n, f) == n; fclose (f); return ok; }
};
