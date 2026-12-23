// La session complète : transport, boucle, écoute en direct, enregistrement. Inclus par host.cpp.
//   op-proto session PROJET --script="H verbe args; ..." [--out=S.f32] [--block=32] [--session-block=512] [--seconds=5]
//                    [--listen=GROUPE:canal[:n],...] [--input=noise|loopback|silence|impulse|sine] [--inputs=8] [--inlat=64] [--outlat=96]
//                    [--device=offline|paced|real] [--stall-ms=X] [--count-allocs]
// Verbes, exécutés à l'horloge H (échantillons sortis de la carte) : play T | seek T | stop | loop A B (0 0 : sans) |
// arm CHEMIN canal:n[,canal:n…] (ouvre tout) | rec, mêmes mots (arme au besoin, puis démarre) | recstop | diskstall MS |
// listen GROUPE canal [n] | unlisten GROUPE canal (GROUPE -1 : l'onglet Entrées, après le Main). T, A, B en échantillons de timeline.
//
// Deux moteurs. Tout ce qui est en AVAL d'une entrée écoutée tourne au petit bloc sur le fil de la carte, sans rien
// attendre ; le reste (« la session ») au gros bloc, en avance, sur ses propres fils. Entre les deux, des anneaux à
// l'horloge. `offline` : le même code, pas à pas, donc reproductible.
#pragma once

struct Listen { int node = -1, first = 0, count = 1; bool keys() const { return count == 0; } };      // count 0 : le clavier, pas un micro

// Où passe le temps d'un bloc de la carte : prise, moteur (dont plugins), banc. Et les défauts de page du processus.
static thread_local uint64_t tlPlugin = 0, tlWorst = 0; static thread_local int tlWorstId = -1;
// Compteurs du fil, par type de cœur (0 = P, 1 = E) : appel privé, pour le diagnostic seulement.
struct Counts { uint64_t ins, cyc, user, sys; }; struct CoreCounts { Counts c[2] {}; };
static CoreCounts counts() { static auto f = (int (*) (int, void*, size_t)) dlsym (RTLD_DEFAULT, "thread_selfcounts"); CoreCounts r; if (f) f (4, r.c, sizeof r.c); return r; }
static long pageFaults() { task_events_info_data_t e; mach_msg_type_number_t n = TASK_EVENTS_INFO_COUNT; return task_info (mach_task_self(), TASK_EVENTS_INFO, (task_info_t) &e, &n) == KERN_SUCCESS ? e.faults : 0; }

struct GraphCtx { Ctx base; std::vector<Plug>* plugs = nullptr; };
static void sessionProcess (void* c, int32_t id, float* const* ch, const float* const* key, int32_t n, const OPMidi* ev, int32_t nev, const OPTick* ticks, int32_t nticks) {
    setRole (2);
    juce::AudioBuffer<float> b (const_cast<float**> (ch), 2, n);
    fillMidi (id, ev, nev); const uint64_t t = mach_absolute_time(); runPlugin ((*((GraphCtx*) c)->plugs)[(size_t) id], b, *tlMidi, ticks, nticks, key); { const uint64_t d = mach_absolute_time() - t; tlPlugin += d; if (d > tlWorst) { tlWorst = d; tlWorstId = id; } }
    setRole (1);
}

struct Graph {
    std::vector<OPNode> nodes; std::vector<OPSend> sends; std::vector<int> from; GraphCtx ctx; void* eng = nullptr;
    int put (OPNode n, int origin) { nodes.push_back (n); from.push_back (origin); return (int) nodes.size() - 1; }
    ~Graph() { if (eng) op_destroy (eng); }
};
struct Pair {
    Graph ses, path; std::vector<Listen> listens; std::vector<char> live; std::map<int, void*> rings; std::vector<int> inputs; int64_t lead = 0; bool hasKeys() const { for (auto& l : listens) if (l.keys()) return true; return false; }   // rings : par nœud du projet
    ~Pair() { op_destroy (path.eng); op_destroy (ses.eng); path.eng = ses.eng = nullptr; for (auto& r : rings) op_ring_destroy (r.second); }
};
static int realKey (int i) { return 2 * (i + 1); }
static int inputKey (const Listen& l) { return 2 * (70000 + (l.node + 1) * 64 + (l.keys() ? 63 : l.first)); }

struct Event { long at; std::vector<std::string> w; };
struct Take { std::string path; int first, count; };
struct RecRun { void* rec = nullptr; int64_t c0 = 0, c1 = -1; std::vector<Take> takes; };

struct Session {
    Plan& plan; double sr; int H, S; bool offline; int workers;
    int64_t delay = 0, margin = 256, ahead = 0;
    std::vector<Plug> owned; FxBuild built;
    std::vector<std::vector<OPFx>> fx; std::vector<OPSource> src;
    void* keys = op_midi_in_create(); void* map = op_map_create(); std::unique_ptr<Pair> pair;
    std::atomic<int64_t> now { 0 }; int64_t written = 0; OPSeg seg {};
    std::atomic<void*> rec { nullptr }; RecRun run; std::vector<std::string> log; std::vector<int64_t> maps; std::string error;

    Session (Plan& p, double rate, int h, int s, bool off, int w) : plan (p), sr (rate), H (h), S (s), offline (off), workers (w) { ahead = 2 * S; }
    ~Session() { pair.reset(); old.reset(); trans.reset(); next.reset(); if (trash.valid()) trash.wait(); op_map_destroy (map); op_midi_in_destroy (keys); }

    // Les plugins sont préparés une fois, au plus gros bloc : ils passent d'un moteur à l'autre sans être réouverts.
    bool open (juce::AudioPluginFormatManager& fm) {
        for (auto& s : plan.sounds) src.push_back ({ { s->data.getNumChannels() > 0 ? s->data.getReadPointer (0) : nullptr, s->data.getNumChannels() > 1 ? s->data.getReadPointer (1) : nullptr }, s->data.getNumSamples(), s->sr });
        fx.resize (plan.nodes.size());
        for (size_t i = 0; i < plan.nodes.size(); ++i) built.make (plan.fx[i], fx[i], [&] (const FxDef& f, std::vector<OPFx>& to) {
            OPFx o {}; o.host = -1; o.kind = f.kind;
            for (int k : f.plugins) {
                juce::String err; auto q = makePlugin (fm, plan.plugins[(size_t) k], sr, S, err); if (! q) { fprintf (stderr, "plugin absent, laissé de côté : %s (%s) %s\n", plan.plugins[(size_t) k].name.toRawUTF8(), plan.plugins[(size_t) k].identifier.toRawUTF8(), err.toRawUTF8()); continue; }
                o.key = k == f.plugins[0] ? f.key : 0; o.id = (int) owned.size(); o.latency = q->getLatencySamples(); built.lag (o, q); to.push_back (o); owned.push_back (std::move (q));
            }
            return true;
        });
        openTails (plan, [&] (int i) { for (auto& f : fx[(size_t) i]) if (f.kind == OP_FX_INSTRUMENT) return owned[(size_t) f.id]->getTailLengthSeconds(); return 0.0; });
        seg.clock = -(int64_t (1) << 40); op_map_push (map, &seg);
        return true;
    }

    bool emits (size_t i) const {
        if (plan.nodes[i].kind == OP_MIDI) return true;
        if (plan.nodes[i].kind != OP_GROUP || (! plan.fx[i].empty() && plan.fx[i][0].kind == OP_FX_INSTRUMENT)) return false;
        for (size_t k = 0; k < plan.nodes.size(); ++k) if (plan.nodes[k].parent == (int) i && emits (k)) return true;
        return false;
    }
    static void lay (Graph& g, OPSend s, const std::vector<int>& in) { s.from = in[(size_t) s.from]; s.to = in[(size_t) s.to]; g.sends.push_back (s); }
    static OPNode keyDouble (const OPSend& s) { OPNode d {}; d.kind = OP_GROUP; d.parent = -1; d.start = -1e5; d.duration = 2e5; d.speed = 1; d.key = realKey (s.to) + 1; return d; }
    static OPNode keyFeed() { OPNode f {}; f.kind = OP_FEED; f.parent = -1; f.speed = 1; return f; }
    static void keyIn (Graph& g, OPSend s, const std::vector<int>& in, int to) { s.from = in[(size_t) s.from]; s.to = to; s.key = 0; g.sends.push_back (s); }
    static void keyOut (Graph& g, OPSend s, int from, const std::vector<int>& in) { s.from = from; s.to = in[(size_t) s.to]; g.sends.push_back (s); }
    std::unique_ptr<Pair> build (const std::vector<Listen>& listens, bool fadeIn = false) {
        auto P = std::make_unique<Pair>(); P->listens = listens; auto& ses = P->ses; auto& path = P->path; const size_t N = plan.nodes.size();
        std::vector<char> live (N); std::vector<int> todo; for (auto& l : listens) todo.push_back (l.node);
        while (! todo.empty()) { const int i = todo.back(); todo.pop_back(); if (i < 0 || live[(size_t) i]) continue; live[(size_t) i] = 1; todo.push_back (plan.nodes[(size_t) i].parent); for (auto& s : plan.sends) if (s.from == i) todo.push_back (s.to); }
        // Un clip dont les notes montent vers un instrument en direct doit être du même côté que lui : un message ne passe pas l'anneau.
        for (bool more = true; more;) { more = false; for (size_t i = 0; i < N; ++i) if (! live[i] && emits (i) && live[(size_t) plan.nodes[i].parent]) more = live[i] = 1; }
        std::vector<int> inS (N, -1), inL (N, -1); struct F { int s, f, i; }; std::vector<F> feeds;   // nœud de la session, FEED du trajet, nœud du projet
        OPNode out {}; out.kind = OP_MASTER; out.parent = -1; out.speed = 1; path.put (out, -1);
        // Un nœud live a dans la session un double sans plugins ni fenêtre : il additionne ce qui est lu et le dépose.
        for (size_t i = 0; i < N; ++i) {
            auto n = plan.nodes[i]; n.key = realKey ((int) i);
            if (! live[i]) { inS[i] = ses.put (n, (int) i); continue; }
            OPNode m = n; if (m.kind == OP_MASTER) m.kind = OP_STEM; inL[i] = path.put (m, (int) i);
            OPNode d {}; d.kind = n.kind == OP_MASTER ? OP_MASTER : OP_GROUP; d.parent = -1; d.start = -1e5; d.duration = 2e5; d.speed = 1; d.key = n.key + 1; inS[i] = ses.put (d, -1);
        }
        for (size_t i = 0; i < N; ++i) {
            const int par = plan.nodes[i].parent; const bool master = plan.nodes[i].kind == OP_MASTER;
            if (live[i]) path.nodes[(size_t) inL[i]].parent = master ? 0 : inL[(size_t) par]; else if (par >= 0) ses.nodes[(size_t) inS[i]].parent = inS[(size_t) par];
            if (! live[i] && ! master) continue;
            OPNode f {}; f.kind = OP_FEED; f.parent = live[i] ? inL[i] : 0; f.speed = 1; feeds.push_back ({ inS[i], path.put (f, -1), (int) i });
        }
        for (auto& l : listens) { OPNode in {}; in.kind = l.keys() ? OP_KEYS : OP_INPUT; in.parent = l.node < 0 ? 0 : inL[(size_t) l.node]; in.speed = 1; in.source = l.first; in.channels = l.count; in.key = inputKey (l); in.gain_db = fadeIn ? -96.0f : 0.0f; P->inputs.push_back (path.put (in, -1)); }
        for (size_t k = 0; k < plan.sends.size(); ++k) {
            const auto s = plan.sends[k]; const bool a = live[(size_t) s.from], b = live[(size_t) s.to];
            if (s.key <= 0 || a == b) { lay (a ? path : ses, s, a ? inL : inS); continue; }
            // Une clé calculée par la session pour un effet du trajet : un double la dépose dans son anneau à elle, un FEED la relit.
            const int d = ses.put (keyDouble (s), -1), f = path.put (keyFeed(), -1); keyIn (ses, s, inS, d); keyOut (path, s, f, inL); feeds.push_back ({ d, f, (int) (N + k) });
        }
        create (path, H, 0); for (size_t k = 0; k < listens.size(); ++k) if (listens[k].keys()) op_set_keys (path.eng, P->inputs[k], keys);
        for (auto& [s, f, i] : feeds) { auto& n = ses.nodes[(size_t) s]; n.lead = n.parent < 0 ? op_node_lead (path.eng, f) : 0; P->lead = std::max<int64_t> (P->lead, n.lead); }
        create (ses, S, workers);
        for (auto& [s, f, i] : feeds) { void* r = op_ring_create ((int) (8 * S + 2 * P->lead)); P->rings[i] = r; op_set_ring (ses.eng, s, r); op_set_ring (path.eng, f, r); }
        if (fadeIn) for (int i : P->inputs) op_set_gain (path.eng, i, 0, 0);       // 50 ms, à partir du premier bloc
        P->live = std::move (live); return P;
    }
    void create (Graph& g, int block, int w) {
        g.ctx.base.periodMs = 1000.0 * block / sr; g.ctx.base.rt = ! offline; g.ctx.plugs = &owned;
        for (size_t i = 0; i < g.nodes.size(); ++i) { g.nodes[i].fx = nullptr; g.nodes[i].num_fx = 0; if (g.from[i] >= 0) { auto& f = fx[(size_t) g.from[i]]; g.nodes[i].fx = f.data(); g.nodes[i].num_fx = (int) f.size(); } }
        OPConfig c {}; c.sr = sr; c.block = block; c.workers = w; c.spin = 1000; c.offline = offline; c.nodes = g.nodes.data(); c.num_nodes = (int) g.nodes.size(); c.sends = g.sends.data(); c.num_sends = (int) g.sends.size();
        c.sources = src.data(); c.num_sources = (int) src.size(); c.sinc = op_sinc_table (offline, &c.sinc_len, &c.sinc_inc); c.ctx = &g.ctx; c.process = sessionProcess; c.thread_start = threadStart; c.thread_stop = threadStop;
        g.eng = op_create (&c); op_set_map (g.eng, map);
    }

    // ---------------- le fil de la session
    int64_t preroll() const { return (int64_t) op_preroll (pair->ses.eng) * S; }
    // Un geste qu'on doit entendre tout de suite : ce qui était prêt d'avance est refait à partir de `clock`.
    int64_t cue (int64_t time, bool playing) {
        const int64_t c = (now.load() + H + pair->lead + (offline ? 0 : margin) + S - 1) / S * S;
        seg.clock = c; seg.playing = playing; seg.time = time < 0 ? op_map_time (map, c, nullptr) : time; op_map_push (map, &seg); maps.push_back (c);
        const int64_t back = c - preroll();
        if (back < written) { for (auto& r : pair->rings) op_ring_rewind (r.second, c); written = back; }
        return c;
    }
    // Une boucle qui change ne refait rien : elle vaut à partir de ce qui n'est pas encore calculé.
    void loop (int64_t a, int64_t b) {
        const int64_t h = written + preroll(); int32_t playing = 0; seg.time = op_map_time (map, h, &playing); seg.clock = h; seg.playing = playing; seg.loop_in = a; seg.loop_out = b; op_map_push (map, &seg); maps.push_back (h);
    }
    // ---------------- la bascule de l'écoute, en lecture ou à l'arrêt
    // Les plugins d'un nœud changent de moteur ; la session a de l'avance sur la carte, le trajet n'en a pas.
    // ALLUMER : la session s'arrête à W, là où elle en est ; le nouveau trajet prend sa suite quand la carte arrive à W.
    // COUPER : il faut rattraper l'avance. L'entrée se tait, puis un moteur de TRANSIT (les nœuds qui s'en vont) prend la suite
    // du trajet et tourne deux fois par rappel, vers les anneaux du nouveau trajet ; quand il a rejoint la session, elle
    // le remplace. Les gestes de transport attendent la fin de la bascule (quelques dizaines de ms).
    enum Step { rest, building, waitW, fading, transit } step = rest;
    std::unique_ptr<Pair> next, old; std::unique_ptr<Graph> trans; std::future<void> work, trash; int64_t mark = 0; long gone = 0;
    std::atomic<Graph*> livePath { nullptr }, swapTo { nullptr }, liveTrans { nullptr }; std::atomic<Graph*> swapTrans { nullptr };
    std::atomic<int64_t> swapAt { 0 }, transPos { 0 }, limit { 0 }; std::vector<std::pair<bool, Listen>> asked; bool on = false;
    bool busy() const { return step != rest || ! asked.empty(); }
    // Ce qui était live et ne le sera plus, plus les doubles de ce qui le reste : tout ce que le nouveau trajet lit.
    std::unique_ptr<Graph> buildTransit (Pair& a, Pair& b) {
        auto g = std::make_unique<Graph>(); std::vector<int> in (plan.nodes.size(), -1); std::vector<std::pair<int, void*>> rings;
        for (size_t i = 0; i < in.size(); ++i) if (a.live[i]) {
            if (b.live[i]) for (size_t k = 0; k < b.ses.nodes.size(); ++k) { if (b.ses.nodes[k].key == realKey ((int) i) + 1) in[i] = g->put (b.ses.nodes[k], -1); }
            else { auto n = plan.nodes[i]; n.key = realKey ((int) i); in[i] = g->put (n, (int) i); }
            if (b.rings.count ((int) i)) rings.push_back ({ in[i], b.rings[(int) i] });
        }
        for (size_t i = 0; i < in.size(); ++i) if (a.live[i]) {
            if (! b.live[i] && plan.nodes[i].parent >= 0) g->nodes[(size_t) in[i]].parent = in[(size_t) plan.nodes[i].parent];
            OPNode f {}; f.kind = OP_FEED; f.parent = in[i]; f.speed = 1; rings.push_back ({ g->put (f, -1), a.rings[(int) i] });
        }
        for (size_t k = 0; k < plan.sends.size(); ++k) {
            const auto s = plan.sends[k]; const int id = (int) (in.size() + k); const bool from = a.live[(size_t) s.from], to = a.live[(size_t) s.to];
            if (from && ! b.live[(size_t) s.from]) {
                if (s.key > 0 && b.live[(size_t) s.to]) { const int d = g->put (keyDouble (s), -1); keyIn (*g, s, in, d); rings.push_back ({ d, b.rings[id] }); }
                else lay (*g, s, in);
            } else if (! from && to && s.key > 0 && ! b.live[(size_t) s.to]) { const int f = g->put (keyFeed(), -1); keyOut (*g, s, f, in); rings.push_back ({ f, a.rings[id] }); }
        }
        create (*g, H, 0); for (auto& [i, r] : rings) op_set_ring (g->eng, i, r);
        return g;
    }
    // Témoin des bancs : sans rien transmettre, la bascule doit s'entendre.
    const bool amnesia = getenv ("OP_NO_ADOPT") != nullptr;
    void adopt (Graph& d, Graph& f, int64_t c) const { if (! amnesia) op_adopt (d.eng, f.eng, c); }
    void toggle() {
        if (step == rest) {
            if (asked.empty() || (trash.valid() && trash.wait_for (std::chrono::seconds (0)) != std::future_status::ready)) return;
            if (trash.valid()) trash.get();
            auto l = pair->listens; auto [o, x] = asked.front(); asked.erase (asked.begin()); on = o;
            if (on) l.push_back (x); else l.erase (std::remove_if (l.begin(), l.end(), [x = x] (auto& y) { return inputKey (y) == inputKey (x); }), l.end());
            if (l.size() == pair->listens.size()) return;
            if (! on) for (size_t k = 0; k < pair->listens.size(); ++k) if (inputKey (pair->listens[k]) == inputKey (x)) { if (x.keys()) { keysOn = false; op_midi_in_mute (keys, 1); } else op_set_gain (pair->path.eng, pair->inputs[k], -96, 0); }
            mark = now.load() + (int64_t) (sr * 0.05) + 2 * H + pair->lead;       // les plugins rendent d'abord ce qu'ils retiennent de l'entrée
            auto job = [this, l] { next = build (l, on); if (! on) trans = buildTransit (*pair, *next); };
            if (offline) job(); else work = std::async (std::launch::async, job);
            step = building;
        }
        if (step == building) {
            if (work.valid()) { if (work.wait_for (std::chrono::seconds (0)) != std::future_status::ready) return; work.get(); }
            if (on) {
                if (written < now.load() + 4 * H) return;                                    // pas assez d'avance : au tour suivant
                adopt (next->ses, pair->ses, written); adopt (next->path, pair->ses, written);
                swapAt.store (written); swapTrans.store (nullptr); swapTo.store (&next->path, std::memory_order_release);
                if (pair->hasKeys() != next->hasKeys()) { op_midi_in_mute (keys, 0); keysOn = true; }
                old = std::move (pair); pair = std::move (next); step = waitW;
            } else step = fading;
        }
        if (step == fading && now.load() >= mark) {
            limit.store (written, std::memory_order_release); transPos.store (INT64_MIN); swapAt.store (INT64_MIN); swapTrans.store (trans.get()); swapTo.store (&next->path, std::memory_order_release); step = transit; return;
        }
        if (step == waitW && ! swapTo.load (std::memory_order_acquire)) finish();
        if (step == transit) {
            if (transPos.load (std::memory_order_acquire) != written) { limit.store (written, std::memory_order_release); return; }
            adopt (next->ses, pair->ses, written); adopt (next->ses, *trans, written);
            liveTrans.store (nullptr); mark = now.load() + 2 * H; old = std::move (pair); pair = std::move (next); step = waitW;
        }
    }
    void finish() {
        if (! on && ! offline && now.load() < mark) return;                                  // le fil audio a lâché le transit
        for (auto& r : old->rings) gone += op_ring_missed (r.second);
        log.push_back ("{\"toggled\":" + std::to_string (on) + ",\"clock\":" + std::to_string (on ? swapAt.load() : now.load()) + "}");
        auto drop = [o = old.release(), t = trans.release()] { delete o; delete t; }; if (offline) drop(); else trash = std::async (std::launch::async, drop);
        step = rest;
    }
    std::vector<float> sl, srr; double stallMs = 0; long stalls = 0;
    void serve (const std::atomic<bool>* quit = nullptr) {
        sl.resize ((size_t) S); srr.resize ((size_t) S);
        while (written < now.load() + H + ahead && ! (quit && quit->load())) {
            if (step == transit && transPos.load (std::memory_order_acquire) == written) return;      // rejoint : `toggle` prend la main
            setRole (1); op_process (pair->ses.eng, written, sl.data(), srr.data(), 0); setRole (0); written += S; if (step == transit) limit.store (written, std::memory_order_release);
            if (stallMs > 0 && (written / S) % 100 == 0) { usleep ((useconds_t) (stallMs * 1000)); ++stalls; }
        }
    }

    // ---------------- l'enregistrement
    bool arm (const std::string& prefix, const std::string& chans) {
        std::vector<const char*> p; std::vector<int32_t> f, n; run = {};
        for (auto& t : juce::StringArray::fromTokens (chans, ",", "")) { const int a = t.getIntValue(), k = std::max (1, t.fromFirstOccurrenceOf (":", false, false).getIntValue()); run.takes.push_back ({ prefix + "_" + std::to_string (a) + ".wav", a, k }); }
        for (auto& t : run.takes) { p.push_back (t.path.c_str()); f.push_back (t.first); n.push_back (t.count); }
        run.rec = op_rec_open (p.data(), f.data(), n.data(), (int) p.size(), sr, 10, delay);
        if (! run.rec) { log.push_back ("{\"rec\":\"impossible\"}"); return false; }
        rec.store (run.rec); return true;
    }
    void stopRec (int64_t c1) { if (run.rec && run.c1 < 0) { run.c1 = c1; op_rec_stop (run.rec, c1); } }
    int64_t idle = -1;
    // Tout ce qui a été joué est arrivé (ou le disque refuse) : le fil audio lâche la prise, puis on ferme.
    bool finishRec (bool force = false) {
        if (! run.rec) return true;
        const int st = op_rec_status (run.rec);
        if (! force && (st == 0 || (run.c1 < 0 && st > 0))) return false;
        rec.store (nullptr); if (idle < 0) idle = now.load();
        if (! force && ! offline && now.load() < idle + 4 * H) return false;
        std::vector<int64_t> fr (run.takes.size()), lost (run.takes.size()); op_rec_close (run.rec, fr.data(), lost.data()); run.rec = nullptr; idle = -1;
        for (size_t i = 0; i < run.takes.size(); ++i) {
            std::vector<int64_t> j (2 * 4096); const int k = op_map_journal (map, run.c0, run.c0 + fr[i], j.data(), 4096);
            std::string s = "{\"rec\":\"" + run.takes[i].path + "\",\"first\":" + std::to_string (run.takes[i].first) + ",\"count\":" + std::to_string (run.takes[i].count) + ",\"c0\":" + std::to_string (run.c0) + ",\"c1\":" + std::to_string (run.c1)
                + ",\"frames\":" + std::to_string (fr[i]) + ",\"lost\":" + std::to_string (lost[i]) + ",\"status\":" + std::to_string (st) + ",\"journal\":[";
            for (int q = 0; q < std::min (k, 4096); ++q) s += (q ? ",[" : "[") + std::to_string (j[(size_t) (2 * q)]) + "," + std::to_string (j[(size_t) (2 * q + 1)]) + "]";
            log.push_back (s + "]}");
        }
        return true;
    }

    void run_event (const Event& e) {
        auto& w = e.w; auto n = [&] (size_t i) { return i < w.size() ? atoll (w[i].c_str()) : 0ll; }; int64_t c = now.load();
        if (w[0] == "play" || w[0] == "seek") c = cue (n (1), w[0] == "play" || seg.playing);
        else if (w[0] == "stop") { c = cue (-1, false); stopRec (c); }
        else if (w[0] == "loop") loop (n (1), n (2));
        else if (w[0] == "rec") { if (run.rec || (w.size() > 2 && arm (w[1], w[2]))) { c = seg.playing ? now.load() : cue (-1, true); run.c0 = c; op_rec_start (run.rec, c); } }
        else if (w[0] == "arm") arm (w[1], w[2]);
        else if (w[0] == "recstop") stopRec (c);
        else if (w[0] == "minfree") op_rec_min_free (n (1));
        else if (w[0] == "diskstall") { if (run.rec) op_rec_stall (run.rec, n (1)); }
        else more (e, c);
        log.push_back ("{\"event\":\"" + w[0] + "\",\"press\":" + std::to_string (e.at) + ",\"clock\":" + std::to_string (c) + "}");
    }
    int groupNode (int k) const { if (k < 0) return -1; for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_GROUP && k-- == 0) return (int) i; return -2; }
    void more (const Event& e, int64_t&) {
        auto& w = e.w; Listen l { groupNode (w.size() > 1 ? atoi (w[1].c_str()) : 0), w.size() > 2 ? atoi (w[2].c_str()) : 0, w.size() > 3 ? atoi (w[3].c_str()) : 1 }; if (w.size() > 2 && w[2] == "keys") l.count = 0;
        if ((w[0] == "listen" || w[0] == "unlisten") && l.node >= -1) asked.push_back ({ w[0] == "listen", l }); else log.push_back ("{\"inconnu\":\"" + w[0] + "\"}");
    }

    // ---------------- le fil de la carte
    // ---------------- le clavier : un fil MIDI. L'heure d'arrivée devient une horloge, d'après le dernier rappel de la carte.
    std::atomic<bool> keysOn { false }; std::atomic<uint32_t> stampSeq { 0 }; std::atomic<int64_t> stampClock { 0 }; std::atomic<uint64_t> stampTime { 0 };
    struct Played { int64_t clock; uint8_t b[3]; }; std::vector<Played> played; int64_t outLat = 0;
    void stamp (uint64_t t) { stampSeq.fetch_add (1); stampClock.store (now.load()); stampTime.store (t); stampSeq.fetch_add (1); }
    int64_t clockAt (uint64_t t) const {
        for (;;) { const uint32_t s = stampSeq.load(); const int64_t c = stampClock.load(); const uint64_t u = stampTime.load(); if ((s & 1) || stampSeq.load() != s) continue; return c + std::llround ((ticksToMs (t > u ? t - u : u - t) * (t > u ? 1 : -1)) * sr / 1000); }
    }
    void key (int64_t clock, uint8_t a, uint8_t b, uint8_t c) { if (keysOn.load()) op_midi_in_push (keys, clock, a, b, c); played.push_back ({ clock, { a, b, c } }); }
    std::vector<float> tl = std::vector<float> (4096), tr = tl;
    uint64_t ph[4] {};
    void callback (const float* const* in, float* l, float* r) {
        const int64_t c = now.load (std::memory_order_relaxed); tlPlugin = tlWorst = 0; tlWorstId = -1; ph[0] = mach_absolute_time();
        if (void* q = rec.load (std::memory_order_acquire)) op_rec_push (q, c, in, H);        // d'abord : rien de ce qui suit n'y touche
        ph[1] = mach_absolute_time();
        Graph* p = livePath.load (std::memory_order_relaxed);
        if (Graph* q = swapTo.load (std::memory_order_acquire); q && c >= swapAt.load()) {
            adopt (*q, *p, c);
            if (Graph* t = swapTrans.load()) { adopt (*t, *p, c); transPos.store (c); liveTrans.store (t); }
            livePath.store (p = q); swapTo.store (nullptr, std::memory_order_release);
        }
        if (Graph* t = liveTrans.load (std::memory_order_acquire)) for (int k = 0; k < 2; ++k) {
            const int64_t at = transPos.load (std::memory_order_relaxed); if (at + H > limit.load (std::memory_order_acquire)) break;
            op_process (t->eng, at, tl.data(), tr.data(), 0); transPos.store (at + H, std::memory_order_release);
        }
        op_set_input (p->eng, in); op_process (p->eng, c, l, r, 0);
        ph[2] = mach_absolute_time(); ph[3] = tlPlugin;
        now.store (c + H, std::memory_order_release);
    }
    long missed() const { long m = gone; for (auto& r : pair->rings) m += op_ring_missed (r.second); return m; }
};

// Un bruit que le banc sait refaire : la valeur ne dépend que du canal et de l'horloge.
static inline float noiseAt (int64_t clock, int ch) {
    uint64_t x = (uint64_t) clock * 0x9E3779B97F4A7C15ull + (uint64_t) (ch + 1) * 0xD1B54A32D192ED03ull; x ^= x >> 32; x *= 0xD6E8FEB86659FD93ull; x ^= x >> 32;
    return (float) ((int32_t) (x & 0xffffff) - 0x800000) / 8388608.0f * 0.25f;
}

static int session (std::map<std::string, std::string>& a, const std::vector<std::string>& pos) {
    auto opt = [&] (const char* k, double d) { return a.count (k) ? atof (a[k].c_str()) : d; };
    const std::string device = a.count ("device") ? a["device"] : "offline"; const bool offline = device == "offline", counting = a.count ("count-allocs");
    const int H = (int) opt ("block", 32), S = (int) opt ("session-block", 512), nin = std::max (2, (int) opt ("inputs", 8)); const double sr = opt ("sr", 48000), seconds = opt ("seconds", 5), period = 1000.0 * H / sr;
    if (S % H) { fprintf (stderr, "bloc de session non multiple\n"); return 2; }
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread(); juce::ScopedNoDenormals nd;
    Plan plan; if (! loadPlan (plan, juce::File::getCurrentWorkingDirectory().getChildFile (pos[1]), true)) return 2;
    juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm);

    std::vector<Event> script;
    for (auto& s : juce::StringArray::fromTokens (a["script"], ";", "")) { Event e; auto w = juce::StringArray::fromTokens (s.trim(), " ", ""); if (w.size() < 2) continue; e.at = atol (w[0].toRawUTF8()); for (int i = 1; i < w.size(); ++i) e.w.push_back (w[i].toStdString()); script.push_back (e); }
    std::vector<Listen> listens; std::vector<int> groups; for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_GROUP) groups.push_back ((int) i);
    for (auto& s : juce::StringArray::fromTokens (a["listen"], ",", "")) { auto w = juce::StringArray::fromTokens (s, ":", ""); if (w.size() < 2 || w[0].getIntValue() >= (int) groups.size()) return 2; listens.push_back ({ w[0].getIntValue() < 0 ? -1 : groups[(size_t) w[0].getIntValue()], w[1].getIntValue(), w[1] == "keys" ? 0 : w.size() > 2 ? w[2].getIntValue() : 1 }); }

    if (counting) malloc_logger = onMalloc;
    Session x (plan, sr, H, S, offline, (int) opt ("workers", 6)); const int inLat = (int) opt ("inlat", 64) + H, outLat = (int) opt ("outlat", 96) + H; x.delay = inLat + outLat; x.outLat = outLat; plan.sr = sr;
    if (a.count ("ahead")) x.ahead = (int64_t) opt ("ahead", 2) * S; x.stallMs = opt ("stall-ms", 0);
    if (! x.open (fm)) { fprintf (stderr, "%s\n", x.error.c_str()); return 3; }
    x.pair = x.build (listens); x.livePath = &x.pair->path; x.keysOn = x.pair->hasKeys(); x.played.reserve (4096);

    // --- la carte virtuelle : la sortie revient sur les entrées 0 et 1 après `delay`, les autres portent un bruit connu
    const long total = (long) (seconds * sr) / H * H; const std::string kind = a.count ("input") ? a["input"] : "noise"; const size_t loopLen = 1 << 16;
    std::vector<std::vector<float>> in ((size_t) nin, std::vector<float> ((size_t) H)), echo (2, std::vector<float> (loopLen)); std::vector<const float*> ins; for (auto& v : in) ins.push_back (v.data());
    const bool keep = a.count ("out"); std::vector<float> L ((size_t) (keep ? total : H)), R (L.size()); double energy = 0;
    auto block = [&] {
        const int64_t c = x.now.load();
        for (int k = 0; k < nin; ++k) for (int i = 0; i < H; ++i) in[(size_t) k][(size_t) i] = kind == "loopback" && k < 2 ? (c + i >= x.delay ? echo[(size_t) k][(size_t) (c + i - x.delay) % loopLen] : 0.0f) : kind == "silence" ? 0.0f : kind == "impulse" ? (c + i == 48005 ? 0.25f : 0.0f) : kind == "sine" ? 0.25f * std::sin (6.283185307179586 * std::fmod (220.0 / sr * (double) (c + i), 1.0)) : noiseAt (c + i, k);
        float *l = L.data() + (keep ? c : 0), *r = R.data() + (keep ? c : 0); x.callback (ins.data(), l, r);
        for (int i = 0; i < H; ++i) { echo[0][(size_t) (c + i) % loopLen] = l[i]; echo[1][(size_t) (c + i) % loopLen] = r[i]; energy += l[i] * l[i] + r[i] * r[i]; }
    };
    std::atomic<bool> hurry { false };      // une bascule en cours : le fil de la session regarde à chaque rappel
    size_t next = 0; auto due = [&] { return next < script.size() && script[next].at <= x.now.load(); };
    auto drive = [&] (const std::atomic<bool>* quit) { while (due() && ! x.busy()) { x.run_event (script[next]); ++next; x.toggle(); } x.toggle(); x.serve (quit); x.toggle(); x.finishRec(); hurry.store (x.busy()); };

    static pthread_mutex_t witness = PTHREAD_MUTEX_INITIALIZER;      // témoin : l'espion doit voir ces trois-là
    // Les touches : `--keys=HORLOGE:NOTE:DURÉE,…`. Le joueur joue EXACTEMENT avec ce qu'il entend sortir de la carte à cette horloge.
    struct Press { int64_t at; uint8_t a, b, c; }; std::vector<Press> press; size_t np = 0;
    for (auto& s : juce::StringArray::fromTokens (a["keys"], ",", "")) { auto w = juce::StringArray::fromTokens (s, ":", ""); if (w.size() < 3) continue; const int64_t t = w[0].getLargeIntValue() + x.outLat; const auto p = (uint8_t) w[1].getIntValue(); press.push_back ({ t, 0x90, p, 100 }); press.push_back ({ t + w[2].getLargeIntValue(), 0x80, p, 0 }); }
    std::stable_sort (press.begin(), press.end(), [] (auto& p, auto& q) { return p.at < q.at; });
    int xruns = -1; std::vector<double> xrunAt; long onE = 0; struct Slow { long clock; double wall, cpu, before, rec, eng, plug, after; long faults; int worst; double worstPc; CoreCounts k; uint64_t when; }; long f0 = 0; std::vector<Slow> slow; slow.reserve (4096); const double slowPc = opt ("slow", 100);      // blocs hors budget : durée, et part vraiment calculée
    std::vector<double> pct; long late = 0, m0 = 0; double cores = 0;
    if (offline) { threadStart (&x.pair->path.ctx, -1); while (x.now.load() < total) { drive (nullptr); for (; np < press.size() && press[np].at < x.now.load(); ++np) x.key (press[np].at, press[np].a, press[np].b, press[np].c); block(); } threadStop (&x.pair->path.ctx, -1); }
    else {
        pct.reserve ((size_t) (total / H) + 8); std::atomic<bool> quit { false }, done { false }; std::atomic<uint32_t> tick { 0 }; std::atomic<long> nextAt { script.empty() ? LONG_MAX : script[0].at };
        x.pair->ses.ctx.base.rt = false; threadStart (&x.pair->ses.ctx, -1); x.serve(); threadStop (&x.pair->ses.ctx, -1); x.pair->ses.ctx.base.rt = true;
        std::thread driver ([&] { threadStart (&x.pair->ses.ctx, -1); setRole (0);
            while (! quit.load()) { const uint32_t t = tick.load(); drive (&quit); nextAt.store (next < script.size() ? script[next].at : LONG_MAX); if (x.written >= x.now.load() + H + x.ahead && (! due() || x.busy())) waitChangeShared (tick, t, 0, kWait); }
            threadStop (&x.pair->ses.ctx, -1); });
        const uint64_t per = msToTicks (period); const long warm = (long) (sr / 2) / H * H; double c0 = 0, w0 = 0;
        // Comme une vraie carte : l'échéance de chaque bloc est annoncée au système (--interval=0 : sans, pour comparer).
        os_workgroup_interval_t wgi = opt ("interval", 1) != 0 ? AudioWorkIntervalCreate ("op-carte", OS_CLOCK_MACH_ABSOLUTE_TIME, nullptr) : nullptr; int wgErr = 0;
        uint64_t last = 0;
        auto one = [&] (uint64_t at) {      // un rappel de la carte, vraie ou simulée
                const uint64_t t0 = mach_absolute_time(); const long c = (long) x.now.load(); const bool on = c >= warm;
                if (on && w0 == 0) { w0 = ticksToMs (t0); c0 = cpuOf (getpid()); m0 = x.missed(); if (counting) count (true); if (a.count ("witness")) { void* volatile keepIt = malloc (77); free (keepIt); pthread_mutex_lock (&witness); pthread_mutex_unlock (&witness); (void) ::write (-1, "", 0); } }
                if (on && last && t0 - last > per * 3 / 2) ++late; last = t0;
                x.stamp (at); const CoreCounts k0 = counts(); const uint64_t u0 = clock_gettime_nsec_np (CLOCK_THREAD_CPUTIME_ID); block(); const uint64_t u1 = clock_gettime_nsec_np (CLOCK_THREAD_CPUTIME_ID), t1 = mach_absolute_time(); if (on) { pct.push_back (100.0 * (double) (t1 - t0) / (double) per); const CoreCounts k1 = counts(); onE += k1.c[1].cyc - k0.c[1].cyc > k1.c[0].cyc - k0.c[0].cyc; }
                auto pc = [&] (uint64_t t) { return 100.0 * (double) t / (double) per; };
                if (on && pct.back() > slowPc && slow.size() < slow.capacity()) { CoreCounts k = counts(); for (int q = 0; q < 2; ++q) { k.c[q].ins -= k0.c[q].ins; k.c[q].cyc -= k0.c[q].cyc; k.c[q].user -= k0.c[q].user; k.c[q].sys -= k0.c[q].sys; } slow.push_back ({ c, 100.0 * (double) (t1 - t0) / (double) per, (double) (u1 - u0) / 1.0e4 / period, pc (x.ph[0] - t0), pc (x.ph[1] - x.ph[0]), pc (x.ph[2] - x.ph[1]), pc (x.ph[3]), pc (t1 - x.ph[2]), pageFaults() - f0, tlWorstId, pc (tlWorst), k, (uint64_t) time (nullptr) }); f0 = pageFaults(); }
                if (hurry.load() || c / S != (c + H) / S || c + H >= nextAt.load()) { tick.fetch_add (1); wakeShared (tick, kWait); }
        };
        auto ended = [&] { count (false); cores = (cpuOf (getpid()) - c0) / ((ticksToMs (mach_absolute_time()) - w0) / 1000); done.store (true); };
        // Vraie carte : elle donne la cadence, à SA fréquence (refus sinon). Sortie muette (DeviceCb), aucune entrée ouverte : le bruit reste calculé.
        std::unique_ptr<juce::AudioIODeviceType> type; std::unique_ptr<juce::AudioIODevice> dev; DeviceCb cb; bool first = true;
        if (device == "real") {
            type.reset (juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio()); type->scanForDevices();
            const auto names = type->getDeviceNames (false); dev.reset (type->createDevice (a.count ("name") ? juce::String (a["name"]) : names[type->getDefaultDeviceIndex (false)], {}));
            juce::BigInteger outs; outs.setRange (0, 2, true); juce::String err = dev ? juce::String() : juce::String ("introuvable");
            if (dev && dev->getCurrentSampleRate() != sr) err = "fréquence de la carte : " + juce::String (dev->getCurrentSampleRate());
            if (err.isEmpty()) { err = dev->open ({}, outs, sr, H); if (err.isEmpty() && (dev->getCurrentBufferSizeSamples() != H || dev->getCurrentSampleRate() != sr)) err = "bloc ou fréquence refusés"; }
            if (err.isNotEmpty()) { fprintf (stderr, "carte : %s\n", err.toRawUTF8()); quit.store (true); tick++; wakeShared (tick, kWait); driver.join(); return 4; }
            cb.fn = [&] (int n, os_workgroup_t) {
                if (done.load() || n != H) return;
                if (first) { first = false; flushDenormals(); tlMidi = new juce::MidiBuffer(); setRole (1); }
                if (x.now.load() < total) one (mach_absolute_time()); else ended();
            };
        }
        std::thread rt ([&] {
            if (dev) { dev->start (&cb); for (int seen = 0; ! done.load(); usleep (5000)) if (const int n = dev->getXRunCount(); n != seen) { seen = n; xrunAt.push_back ((double) x.now.load() / sr); } xruns = dev->getXRunCount(); dev->stop(); return; }
            threadStart (&x.pair->path.ctx, -1); os_workgroup_join_token_s token; if (wgi) wgErr = os_workgroup_join (wgi, &token); uint64_t at = mach_absolute_time() + per;
            while (x.now.load() < total) {
                mach_wait_until (at); if (wgi) wgErr |= os_workgroup_interval_start (wgi, at, at + per, nullptr);
                one (at);
                if (wgi) wgErr |= os_workgroup_interval_finish (wgi, nullptr);
                at += per; if (mach_absolute_time() > at) at = mach_absolute_time();
            }
            ended(); if (wgi) os_workgroup_leave (wgi, &token); threadStop (&x.pair->path.ctx, -1); });
        // Le joueur : un fil à part, réveillé à l'heure, qui ne connaît que l'heure.
        std::thread player ([&] { if (press.empty()) return; makeRealtime (1); while (x.stampSeq.load() < 200) usleep (1000);
            for (auto& p : press) { if (p.at >= total) break; uint64_t t; for (;;) { const int64_t c = x.stampClock.load(); const uint64_t u = x.stampTime.load(); t = u + msToTicks (1000.0 * (double) (p.at - c) / sr); if (p.at - c < sr / 20) break; usleep (20000); } mach_wait_until (t); const uint64_t n = mach_absolute_time(); x.key (x.clockAt (n), p.a, p.b, p.c); } });
        rt.join(); player.join(); quit.store (true); tick++; wakeShared (tick, kWait); driver.join(); if (wgErr) { fprintf (stderr, "intervalle audio refusé : %d\n", wgErr); return 4; }
    }
    const long missed = x.missed() - m0; malloc_logger = nullptr; x.finishRec (true);
    printf ("{\"live_block\":%d,\"session_block\":%d,\"live_nodes\":%zu,\"session_nodes\":%zu,\"plugins\":%zu,\"lead\":%lld,\"delay\":%lld,\"feed_missed\":%ld,\"rms\":%.6f", H, S, x.pair->path.nodes.size(), x.pair->ses.nodes.size(), x.owned.size(), (long long) x.pair->lead, (long long) x.delay, missed, std::sqrt (energy / (2.0 * (double) total)));
    if (! pct.empty()) { std::sort (pct.begin(), pct.end()); auto q = [&] (double f) { return pct[(size_t) std::min ((double) pct.size() - 1, f * (double) pct.size())]; }; long over = 0; for (double p : pct) over += p > 100;
        printf (",\"budget_ms\":%.3f,\"blocks\":%zu,\"p50\":%.1f,\"p99\":%.1f,\"p999\":%.1f,\"max\":%.1f,\"over_budget\":%ld,\"late_callbacks\":%ld,\"stalls\":%ld,\"cores\":%.3f", period, pct.size(), q (.5), q (.99), q (.999), pct.back(), over, late, x.stalls, cores); }
    auto pc = [&] (uint64_t t) { return 100.0 * (double) t / (double) msToTicks (period); };
    printf (",\"xrun_at\":["); for (size_t i = 0; i < xrunAt.size(); ++i) printf ("%s%.3f", i ? "," : "", xrunAt[i]); printf ("]");
    printf (",\"xruns\":%d,\"on_e\":%ld,\"blocks\":%zu,\"names\":[", xruns, onE, pct.size()); for (size_t i = 0; i < x.owned.size(); ++i) printf ("%s\"%s\"", i ? "," : "", x.owned[i]->getName().toRawUTF8());
    printf ("],\"latencies\":["); for (size_t i = 0; i < x.owned.size(); ++i) printf ("%s%d", i ? "," : "", x.owned[i]->getLatencySamples());
    printf ("],\"slow\":["); for (size_t i = 0; i < slow.size(); ++i) { auto& q = slow[i]; printf ("%s[%ld,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%ld,%d,%.1f,%llu,%llu,%.1f,%.1f,%llu,%llu,%llu]", i ? "," : "", q.clock, q.wall, q.cpu, q.before, q.rec, q.eng, q.plug, q.after, q.faults, q.worst, q.worstPc, q.k.c[0].ins, q.k.c[0].cyc, pc (q.k.c[0].user + q.k.c[1].user), pc (q.k.c[0].sys + q.k.c[1].sys), q.k.c[1].ins, q.k.c[1].cyc, q.when); } printf ("]");
    if (counting) printf (",\"alloc_engine\":%ld,\"alloc_plugin\":%ld", gAllocEngine.load(), gAllocPlugin.load());
    if (auto f = (void (*) (long*)) dlsym (RTLD_DEFAULT, "spy_counts")) { long v[2]; f (v); printf (",\"locks\":%ld,\"file_io\":%ld", v[0], v[1]); }
    if (gHeldMax.load()) printf (",\"held\":%d,\"held_max\":%d", gHeld.load(), gHeldMax.load());
    // Ce que le clavier a écrit : ce qu'on ENTENDAIT quand la touche est partie, sur la timeline.
    printf (",\"played\":["); for (size_t i = 0; i < x.played.size(); ++i) { auto& p = x.played[i]; printf ("%s[%lld,%lld,%d,%d]", i ? "," : "", (long long) (p.clock - x.outLat), (long long) op_map_time (x.map, p.clock - x.outLat, nullptr), p.b[0], p.b[1]); }
    printf ("],\"maps\":["); for (size_t i = 0; i < x.maps.size(); ++i) printf ("%s%lld", i ? "," : "", (long long) x.maps[i]);
    printf ("],\"log\":["); for (size_t i = 0; i < x.log.size(); ++i) printf ("%s%s", i ? "," : "", x.log[i].c_str()); printf ("]}\n");
    if (keep) { FILE* f = fopen (a["out"].c_str(), "wb"); if (! f) return 7; for (long i = 0; i < total; ++i) { const float v[2] = { L[(size_t) i], R[(size_t) i] }; fwrite (v, 4, 2, f); } fclose (f); }
    return 0;
}
