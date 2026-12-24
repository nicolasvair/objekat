// Le moteur dans l'app : une `Session` (session.h), son fil, et la file des gestes de transport. Inclus par OBJRustEngine.mm, après host.cpp.
// Fils : `open` et le transport sur le fil principal ; `read` sur un fil de fond ; `drive` est le fil de la session ; `callback` celui de la carte.
#pragma once
#include <functional>

struct Player {
    enum Verb { kSeek, kPlay, kStop, kLoop };
    struct Cmd { Verb verb; int64_t time = 0, a = 0, b = 0; };
    const double sr; const int H, S;
    Session x; std::shared_ptr<Doc> last;                      // last : le dernier état raccordé
    std::mutex lock; std::deque<Cmd> cmds; std::shared_ptr<Doc> first;
    std::atomic<bool> quit { false }, ready { false }, hurry { false }; std::atomic<uint32_t> tick { 0 };
    uint64_t posted = 0; std::atomic<uint64_t> done { 0 }; std::atomic<int64_t> landed { INT64_MIN };      // le dernier geste, et l'horloge où il s'entend
    bool playing = false; int64_t want = 0, loopIn = 0, loopOut = 0;                           // fil principal : ce que la main a demandé
    std::atomic<long> oddBlocks { 0 }, late { 0 }, blocks { 0 }; uint64_t lastAt = 0;
    std::thread driver;

    // Le bloc de la session : 512, ou le plus petit multiple du bloc de la carte qui l'atteint.
    static int sessionBlock (int h) { return h >= 512 ? h : (512 + h - 1) / h * h; }
    Player (double rate, int h, juce::AudioPluginFormatManager& fm) : sr (rate), H (h), S (sessionBlock (h)), x (rate, h, sessionBlock (h), false, 6) {
        x.formats = &fm; x.paced = true; driver = std::thread ([this] { run(); });
    }
    // La carte ne nous appelle plus.
    ~Player() { halt(); last.reset(); first.reset(); x.newest.reset(); x.doc.reset(); }
    void halt() { quit.store (true); wake(); if (driver.joinable()) driver.join(); }                 // après lui, plus personne ne joue ses plugins
    void wake() { tick.fetch_add (1); wakeShared (tick, kWait); }

    // ---- fil de fond
    std::shared_ptr<Doc> read (const juce::var& json, const juce::File& folder, const std::map<juce::String, juce::XmlElement>& living) {
        auto D = x.read (json, folder, &living);
        for (auto it = x.sounds.begin(); it != x.sounds.end();) it = it->second.use_count() == 1 ? x.sounds.erase (it) : std::next (it);      // plus personne ne le joue
        return D;
    }
    // ---- fil principal
    void open (const std::shared_ptr<Doc>& D) {
        x.fit (D, last); const bool one = last == nullptr; last = D;
        { std::lock_guard<std::mutex> g (one ? lock : x.wantLock); if (one) first = D; else x.ready.push_back (D); }
        wake();
    }
    void post (Cmd c) { { std::lock_guard<std::mutex> g (lock); cmds.push_back (c); } if (c.verb != kLoop) ++posted; wake(); }
    int64_t samples (double s) const { return std::llround (s * sr); }
    int64_t head() const { return done.load (std::memory_order_acquire) != posted || x.now.load() < landed.load() ? want : op_map_time (x.map, x.now.load(), nullptr); }
    void play() { if (playing) return; want = head(); playing = true; post ({ kPlay, want }); }
    void stop() { if (! playing) return; want = head(); playing = false; post ({ kStop }); }
    void seek (int64_t t) { want = t; post ({ kSeek, t }); }
    bool loop (int64_t a, int64_t b) { const bool on = b > a && head() < b; loopIn = on ? a : 0; loopOut = on ? b : 0; post ({ kLoop, 0, loopIn, loopOut }); return on; }

    // ---- fil de la session
    void exec (const Cmd& c) {
        if (c.verb == kLoop) { x.loop (c.a, c.b); return; }
        // À l'arrêt, un déplacement ne refait rien entendre ; la boucle, elle, reste celle du dernier segment.
        const int64_t at = x.cue (c.verb == kStop ? -1 : c.time, c.verb == kPlay || (c.verb == kSeek && x.seg.playing));
        if (c.verb == kPlay && recording.load() == 1) { from.store (at); recording.store (2); }
        landed.store (at); done.fetch_add (1, std::memory_order_release);
    }
    bool take (Cmd& c) { std::lock_guard<std::mutex> g (lock); if (cmds.empty()) return false; c = cmds.front(); cmds.pop_front(); return true; }
    bool idle() { std::lock_guard<std::mutex> g (lock); return cmds.empty(); }
    void drive() { x.collect(); for (Cmd c; ! x.busy() && take (c);) { exec (c); x.toggle(); } x.toggle(); x.serve (&quit); x.toggle(); x.log.clear(); x.maps.clear(); hurry.store (x.busy()); }
    void run() {
        Ctx mine; mine.periodMs = 1000.0 * H / sr; mine.rt = true; threadStart (&mine, -1); setRole (0);
        while (! quit.load()) {
            const uint32_t t = tick.load();
            if (! x.pair) {
                std::shared_ptr<Doc> D; { std::lock_guard<std::mutex> g (lock); D = std::move (first); first.reset(); }
                if (D) { x.doc = D; x.begin(); x.pair = x.build (D, {}); x.livePath = &x.pair->path; x.serve (&quit); ready.store (true); }
            }
            if (x.pair) drive();
            if (! x.pair || (x.written >= x.now.load() + H + x.ahead && (x.busy() || idle()))) waitChangeShared (tick, t, 0, kWait);
        }
        ready.store (false); threadStop (&mine, -1);
    }

    // ---- fil de la carte
    void callback (float* l, float* r, int n) {
        const uint64_t t = mach_absolute_time(); if (lastAt && t - lastAt > msToTicks (1500.0 * n / sr)) late.fetch_add (1); lastAt = t; blocks.fetch_add (1);
        if (n % H) oddBlocks.fetch_add (1);
        if (! ready.load() || n % H) { memset (l, 0, sizeof (float) * (size_t) n); memset (r, 0, sizeof (float) * (size_t) n); return; }
        static thread_local bool set = false; if (! set) { set = true; static Ctx none; threadStart (&none, -1); }
        for (int k = 0; k < n; k += H) {
            const int64_t c = x.now.load(); x.callback (nullptr, l + k, r + k); keep (c, l + k, r + k);
            if (hurry.load() || c / S != (c + H) / S) wake();
        }
    }

    // ---- la preuve : ce qui sort, à partir du prochain départ (diagnostic, rien n'est réservé sans elle)
    std::vector<float> tape; std::atomic<int> recording { 0 }; std::atomic<int64_t> from { 0 }, kept { 0 };
    void record (double seconds) { recording.store (0); juce::Thread::sleep (50); tape.assign ((size_t) (seconds * sr) * 2, 0.0f); kept.store (0); recording.store (1); }
    void keep (int64_t c, const float* l, const float* r) {
        if (recording.load() != 2) return; const int64_t a = from.load();
        for (int i = 0; i < H; ++i) { const int64_t k = c + i - a; if (k < 0 || (size_t) (2 * k + 1) >= tape.size()) continue; tape[(size_t) (2 * k)] = l[i]; tape[(size_t) (2 * k + 1)] = r[i]; kept.store (k + 1); }
    }
    bool dump (const char* path) const { FILE* f = fopen (path, "wb"); if (! f) return false; const size_t n = (size_t) kept.load() * 2; const bool ok = fwrite (tape.data(), sizeof (float), n, f) == n; fclose (f); return ok; }
};
