// La session complète : transport, boucle, écoute en direct, enregistrement. Inclus par host.cpp.
//   op-proto session PROJET --script="H verbe args; ..." [--out=S.f32] [--block=32] [--session-block=512] [--seconds=5]
//                    [--listen=GROUPE:canal[:n],...] [--input=noise|loopback|silence|impulse|sine] [--inputs=8] [--inlat=64] [--outlat=96]
//                    [--device=offline|paced|real] [--stall-ms=X] [--count-allocs]
// Verbes, exécutés à l'horloge H (échantillons sortis de la carte) : play T | seek T | stop | loop A B (0 0 : sans) |
// arm CHEMIN canal:n[,canal:n…] (ouvre tout) | rec, mêmes mots (arme au besoin, puis démarre) | recstop | diskstall MS |
// edit CHEMIN : le projet devient celui-là, sans arrêter la lecture (morph.rs) |
// listen GROUPE canal [n] | unlisten GROUPE canal (GROUPE -1 : l'onglet Entrées, après le Main). T, A, B en échantillons de timeline.
//
// Deux moteurs. Tout ce qui est en AVAL d'une entrée écoutée tourne au petit bloc sur le fil de la carte, sans rien
// attendre ; le reste (« la session ») au gros bloc, en avance, sur ses propres fils. Entre les deux, des anneaux à
// l'horloge. `offline` : le même code, pas à pas, donc reproductible.
#pragma once

// Une porte : la file d'UN appareil MIDI vers UN nœud. Un seul fil y dépose à la fois (l'app tient un verrou), et seulement tant qu'elle est ouverte.
struct KeyDoor { void* q = op_midi_in_create(); std::atomic<bool> open { false }; int id = 0; ~KeyDoor() { op_midi_in_destroy (q); } };
struct Listen { int node = -1, first = 0, count = 1, slot = 0; juce::String name {}; std::shared_ptr<KeyDoor> door {}; float db = 0; bool group = false; bool keys() const { return count == 0; } };      // count 0 : un clavier, pas un micro ; group : celui de l'app, qui ne s'écoute que borné et sans boucle

// Où passe le temps d'un bloc de la carte : prise, moteur (dont plugins), banc. Et les défauts de page du processus.
static thread_local uint64_t tlPlugin = 0, tlWorst = 0; static thread_local int tlWorstId = -1;
// Compteurs du fil, par type de cœur (0 = P, 1 = E) : appel privé, pour le diagnostic seulement.
struct Counts { uint64_t ins, cyc, user, sys; }; struct CoreCounts { Counts c[2] {}; };
static CoreCounts counts() { static auto f = (int (*) (int, void*, size_t)) dlsym (RTLD_DEFAULT, "thread_selfcounts"); CoreCounts r; if (f) f (4, r.c, sizeof r.c); return r; }
static long pageFaults() { task_events_info_data_t e; mach_msg_type_number_t n = TASK_EVENTS_INFO_COUNT; return task_info (mach_task_self(), TASK_EVENTS_INFO, (task_info_t) &e, &n) == KERN_SUCCESS ? e.faults : 0; }

// Un état du projet, prêt à jouer. D'un état au suivant, fichiers son et plugins sont les mêmes : seuls les neufs sont ouverts. Fait et défait
// sur le fil principal (un AU ne s'ouvre que là).
struct Doc {
    struct Open { juce::String base; std::shared_ptr<juce::AudioPluginInstance> p; std::shared_ptr<std::array<float, 4>> last; int serial; };
    Plan plan; std::vector<Plug> owned; FxBuild built; std::vector<std::vector<OPFx>> fx; std::vector<void*> meters; std::vector<OPSource> src; std::vector<int> slot;
    std::map<juce::String, Open> open; int fresh = 0;
    int find (const juce::String& name) const { for (size_t i = 0; i < plan.names.size(); ++i) if (plan.names[i] == name) return (int) i; return -1; }
};

struct GraphCtx { Ctx base; std::vector<Plug>* plugs = nullptr; };
static void sessionProcess (void* c, int32_t id, float* const* ch, const float* const* key, int32_t n, const OPMidi* ev, int32_t nev, const OPTick* ticks, int32_t nticks, int64_t time, int32_t playing) {
    setRole (2); tlHead = { time, playing };
    juce::AudioBuffer<float> b (const_cast<float**> (ch), 2, n);
    auto& q = (*((GraphCtx*) c)->plugs)[(size_t) id]; fillMidi (q.serial, ev, nev); const uint64_t t = mach_absolute_time(); runPlugin (q, b, *tlMidi, ticks, nticks, key); { const uint64_t d = mach_absolute_time() - t; tlPlugin += d; if (d > tlWorst) { tlWorst = d; tlWorstId = id; } }
    setRole (1);
}

struct Graph {
    std::vector<OPNode> nodes; std::vector<OPSend> sends; std::vector<int> from; GraphCtx ctx; void* eng = nullptr;
    int put (OPNode n, int origin) { nodes.push_back (n); from.push_back (origin); return (int) nodes.size() - 1; }
    ~Graph() { if (eng) op_destroy (eng); }
};
struct Pair {
    std::shared_ptr<Doc> doc; Graph ses, path; std::vector<Listen> listens; std::vector<char> live; std::map<int, void*> rings; std::vector<int> inputs; int64_t lead = 0; bool hasKeys() const { for (auto& l : listens) if (l.keys()) return true; return false; }   // rings : par nœud du projet
    ~Pair() { op_destroy (path.eng); op_destroy (ses.eng); path.eng = ses.eng = nullptr; for (auto& r : rings) op_ring_destroy (r.second); }
};
// Les clés viennent des noms, pas des rangs : un nœud garde la sienne quand le projet change. Trois plages : nœuds, entrées écoutées, FEED.
static int realKey (int slot) { return 2 * slot; }
static int inputKey (const Listen& l) { return 2 * ((1 << 21) + l.slot * 256 + (l.keys() ? 128 + (l.door ? 1 + l.door->id % 127 : 0) : (l.count == 2 ? 64 : 0) + l.first % 64)); }
static int feedKey (int slot) { return 2 * ((1 << 28) + slot); }

struct Event { long at; std::vector<std::string> w; };
struct Take { std::string path; int first, count; };
struct RecRun { void* rec = nullptr; int64_t c0 = 0, c1 = -1; std::vector<Take> takes; };

struct Session {
    Transport* transport = &gTransport; bool detach = true, ara = false;
    double sr; int H, S; bool offline; int workers; bool best = offline;      // le filtre des fichiers : celui du rendu, ou celui de la lecture
    int64_t delay = 0, margin = 256, ahead = 0;
    std::shared_ptr<Doc> doc;                     // celui de `pair`
    juce::AudioPluginFormatManager* formats = nullptr; std::map<juce::String, std::shared_ptr<Sound>> sounds; std::map<juce::String, int> versions; std::map<juce::String, int> slots; int serials = 0; std::vector<std::shared_ptr<Doc>> docs;      // fil principal
    void* keys = op_midi_in_create(); void* map = op_map_create(); std::unique_ptr<Pair> pair;
    std::atomic<int64_t> now { 0 }; int64_t written = 0; OPSeg seg {};
    std::atomic<void*> rec { nullptr }; RecRun run; std::vector<std::string> log; std::vector<int64_t> maps; std::string error;

    Session (double rate, int h, int s, bool off, int w) : sr (rate), H (h), S (s), offline (off), workers (w) { ahead = 2 * S; }
    // Un raccord en préparation lit `pair` et écrit `next` : l'attendre d'abord (changer de carte juste après un geste).
    ~Session() { if (work.valid()) work.wait(); pair.reset(); old.reset(); trans.reset(); next.reset(); if (trash.valid()) trash.wait(); op_map_destroy (map); op_midi_in_destroy (keys); }

    // Les plugins sont préparés une fois, au plus gros bloc : ils passent d'un moteur à l'autre sans être réouverts.
    // `last` : l'état dont on part. Un plugin dont l'état enregistré a changé est un autre plugin.
    std::shared_ptr<Doc> open (const juce::File& f, const std::shared_ptr<Doc>& last) { auto D = read (juce::JSON::parse (f), f.getParentDirectory()); return D ? fit (D, last) : nullptr; }
    // En deux temps : tout ce qui est long, sur n'importe quel fil (un seul à la fois), puis les plugins, sur le fil principal.
    // Un fichier a changé sur le disque : le prochain document le relit. L'ancien reste à qui le joue encore.
    void forget (const juce::String& path) { sounds.erase (path); ++versions[path]; }
    std::shared_ptr<Doc> read (const juce::var& json, const juce::File& folder, const std::map<juce::String, juce::XmlElement>* living = nullptr) {
        auto D = std::make_shared<Doc>(); auto& plan = D->plan; plan.cache = &sounds; plan.sr = sr; plan.transport = transport; plan.detach = detach; plan.ara = ara; plan.living = living; const bool ok = loadPlan (plan, json, folder, true); plan.living = nullptr; if (! ok) return nullptr;
        for (auto& [path, k] : plan.soundIndex) if (auto v = versions.find (path); v != versions.end()) plan.sounds[(size_t) k]->version = v->second;
        for (auto& s : plan.sounds) D->src.push_back (s->source());
        std::map<juce::String, int> seen; for (auto& n : plan.names) { if (const int k = seen[n]++) n << "#" << k; D->slot.push_back (slotOf (n)); }
        for (auto& d : plan.plugins) { const auto a = d.uid + "|" + d.identifier + "|", z = "|" + juce::String (d.layout.hashCode64()); d.base = d.uid + "|" + d.identifier + z; d.key = a + juce::String (d.state.hashCode64()) + z; }
        printSends (plan); return D;
    }
    // Dans l'app, les instances vivent ailleurs (rack.h) : le document ne fait que les emprunter. Sans elle, il ouvre et ferme les siennes.
    std::function<Doc::Open (const PluginDef&, const juce::String& id)> lend;
    Taps* taps = nullptr; void (*ear) (void*, int32_t, float, const float* const*, int32_t) = nullptr;      // ils survivent à la session
    std::shared_ptr<Doc> fit (const std::shared_ptr<Doc>& D, const std::shared_ptr<Doc>& last) {
        auto& plan = D->plan;
        if (gHosts) gHosts->prefetch (plan.plugins, [&] (const PluginDef& d) { if (! last) return true; if (last->open.count (d.key)) return false; return ! restate || std::none_of (last->open.begin(), last->open.end(), [&] (auto& e) { return e.second.base == d.base; }); });
        D->fx.resize (plan.nodes.size()); D->built.stamp = printFx; D->built.taps = taps;
        D->meters.resize (plan.nodes.size()); if (taps) for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_STEM || plan.nodes[i].kind == OP_MASTER) D->meters[i] = taps->stem (plan.nodes[i].kind == OP_MASTER ? juce::String ("main") : plan.names[i]);
        for (size_t i = 0; i < plan.nodes.size(); ++i) D->built.make (plan.fx[i], D->fx[i], [&] (const FxDef& f, std::vector<OPFx>& to) {
            OPFx o {}; o.host = -1; o.kind = f.kind;
            for (int k : f.plugins) {
                const auto& d = plan.plugins[(size_t) k]; auto id = lend ? d.uid : d.key; while (D->open.count (id)) id << "+";
                std::shared_ptr<juce::AudioPluginInstance> have; std::shared_ptr<std::array<float, 4>> trims; int serial = 0; if (lend) { auto o = lend (d, id); if (! o.p) continue; have = o.p; trims = o.last; serial = o.serial; } else if (last) if (auto it = last->open.find (id); it != last->open.end()) { have = it->second.p; trims = it->second.last; serial = it->second.serial; }
                // Même plugin, autre état : il le reçoit en jouant. Sa queue, et sa fenêtre, restent.
                const auto& base = d.base;
                if (! have && last && restate) for (auto& [other, o2] : last->open) if (o2.base == base && std::none_of (D->open.begin(), D->open.end(), [&] (auto& e) { return e.second.p == o2.p; })) {
                    juce::MemoryBlock mb; if (! mb.fromBase64Encoding (d.state)) break;
                    have = o2.p; trims = o2.last; serial = o2.serial; have->setStateInformation (mb.getData(), (int) mb.getSize()); ++restated; break;
                }
                if (! have) { serial = serials++; ++D->fresh; trims = std::make_shared<std::array<float, 4>>(); trims->fill (NAN); }
                juce::String err; auto q = makePlugin (*formats, d, sr, S, err, have); if (! q) { fprintf (stderr, "plugin absent, laissé de côté : %s (%s) %s\n", d.name.toRawUTF8(), d.identifier.toRawUTF8(), err.toRawUTF8()); continue; }
                // Une instance qui s'en va emporte les notes qu'elle tenait.
                if (! have) { auto one = q.p; q.p = std::shared_ptr<juce::AudioPluginInstance> (one.get(), [one, serial] (auto*) mutable { letGo (serial); one.reset(); }); }
                q.serial = serial; q.last = trims; D->open[id] = { base, q.p, trims, serial }; o.print = 1 + (uint64_t) serial;
                o.key = k == f.plugins[0] ? f.key : 0; o.id = (int) D->owned.size(); o.latency = q->getLatencySamples(); D->built.lag (o, q); D->built.tap (o, d.uid, d.uid, d.uid, d.undo); to.push_back (o); D->owned.push_back (std::move (q));
            }
            return true;
        });
        for (auto& v : D->fx) printFx (v);
        openTails (plan, [&] (int i) { for (auto& f : D->fx[(size_t) i]) if (f.kind == OP_FX_INSTRUMENT) return D->owned[(size_t) f.id]->getTailLengthSeconds(); return 0.0; });
        const auto p = prints (plan); for (size_t i = 0; i < p.size(); ++i) plan.nodes[i].print = p[i];
        docs.push_back (D); return D;
    }
    int slotOf (const juce::String& name) { return slots.emplace (name, (int) slots.size() + 1).first->second; }
    // Sur le fil principal, une fois personne n'y touche plus.
    void prune() { docs.erase (std::remove_if (docs.begin(), docs.end(), [] (auto& d) { return d.use_count() == 1; }), docs.end()); }
    void begin() { seg.clock = -(int64_t (1) << 40); op_map_push (map, &seg); }

    static bool emits (const Doc& D, size_t i) {
        auto& plan = D.plan;
        if (plan.nodes[i].kind == OP_MIDI) return true;
        if (plan.nodes[i].kind != OP_GROUP || (! plan.fx[i].empty() && plan.fx[i][0].kind == OP_FX_INSTRUMENT)) return false;
        for (size_t k = 0; k < plan.nodes.size(); ++k) if (plan.nodes[k].parent == (int) i && emits (D, k)) return true;
        return false;
    }
    static void lay (Graph& g, OPSend s, const std::vector<int>& in) { s.from = in[(size_t) s.from]; s.to = in[(size_t) s.to]; g.sends.push_back (s); }
    static OPNode keyDouble (const Doc& D, const OPSend& s) { OPNode d {}; d.kind = OP_GROUP; d.parent = -1; d.start = -1e5; d.duration = 2e5; d.speed = 1; d.key = realKey (D.slot[(size_t) s.to]) + 1; return d; }
    static OPNode keyFeed() { OPNode f {}; f.kind = OP_FEED; f.parent = -1; f.speed = 1; return f; }
    // Tout ce qui est en aval d'une entrée écoutée, et les clips dont les notes montent vers un instrument en direct : un message ne passe pas l'anneau.
    static std::vector<char> liveOf (const Doc& D, const std::vector<Listen>& listens) {
        auto& plan = D.plan; const size_t N = plan.nodes.size(); std::vector<char> live (N); std::vector<int> todo; for (auto& l : listens) todo.push_back (l.node);
        while (! todo.empty()) { const int i = todo.back(); todo.pop_back(); if (i < 0 || live[(size_t) i]) continue; live[(size_t) i] = 1; todo.push_back (plan.nodes[(size_t) i].parent); for (auto& s : plan.sends) if (s.from == i) todo.push_back (s.to); }
        for (bool more = true; more;) { more = false; for (size_t i = 0; i < N; ++i) if (! live[i] && emits (D, i) && live[(size_t) plan.nodes[i].parent]) more = live[i] = 1; }
        return live;
    }
    static void keyIn (Graph& g, OPSend s, const std::vector<int>& in, int to) { s.from = in[(size_t) s.from]; s.to = to; s.key = 0; g.sends.push_back (s); }
    static void keyOut (Graph& g, OPSend s, int from, const std::vector<int>& in) { s.from = from; s.to = in[(size_t) s.to]; g.sends.push_back (s); }
    std::unique_ptr<Pair> build (const std::shared_ptr<Doc>& D, const std::vector<Listen>& listens, bool fadeIn = false) {
        auto P = std::make_unique<Pair>(); P->doc = D; P->listens = listens; auto& ses = P->ses; auto& path = P->path; auto& plan = D->plan; const size_t N = plan.nodes.size(); auto live = liveOf (*D, listens);
        std::vector<int> inS (N, -1), inL (N, -1); struct F { int s, f, i; }; std::vector<F> feeds;   // nœud de la session, FEED du trajet, nœud du projet
        OPNode out {}; out.kind = OP_MASTER; out.parent = -1; out.speed = 1; out.key = feedKey (0); path.put (out, -1);
        // Un nœud live a dans la session un double sans plugins ni fenêtre : il additionne ce qui est lu et le dépose.
        for (size_t i = 0; i < N; ++i) {
            auto n = plan.nodes[i]; n.key = realKey (D->slot[i]);
            if (! live[i]) { inS[i] = ses.put (n, (int) i); continue; }
            OPNode m = n; if (m.kind == OP_MASTER) m.kind = OP_STEM; inL[i] = path.put (m, (int) i);
            OPNode d {}; d.kind = n.kind == OP_MASTER ? OP_MASTER : OP_GROUP; d.parent = -1; d.start = -1e5; d.duration = 2e5; d.speed = 1; d.key = n.key + 1; inS[i] = ses.put (d, -1);
        }
        for (size_t i = 0; i < N; ++i) {
            const int par = plan.nodes[i].parent; const bool master = plan.nodes[i].kind == OP_MASTER;
            if (live[i]) path.nodes[(size_t) inL[i]].parent = master ? 0 : inL[(size_t) par]; else if (par >= 0) ses.nodes[(size_t) inS[i]].parent = inS[(size_t) par];
            if (! live[i] && ! master) continue;
            OPNode f {}; f.kind = OP_FEED; f.parent = live[i] ? inL[i] : 0; f.speed = 1; f.key = feedKey (D->slot[i]); feeds.push_back ({ inS[i], path.put (f, -1), (int) i });
        }
        for (auto& l : listens) { OPNode in {}; in.kind = l.keys() ? OP_KEYS : OP_INPUT; in.parent = l.node < 0 ? 0 : inL[(size_t) l.node]; in.speed = 1; in.source = l.first; in.channels = l.count; in.key = inputKey (l); in.gain_db = fadeIn ? -96.0f : l.db; P->inputs.push_back (path.put (in, -1)); }
        for (size_t k = 0; k < plan.sends.size(); ++k) {
            const auto s = plan.sends[k]; const bool a = live[(size_t) s.from], b = live[(size_t) s.to];
            if (s.key <= 0 || a == b) { lay (a ? path : ses, s, a ? inL : inS); continue; }
            // Une clé calculée par la session pour un effet du trajet : un double la dépose dans son anneau à elle, un FEED la relit.
            const int d = ses.put (keyDouble (*D, s), -1), f = path.put (keyFeed(), -1); keyIn (ses, s, inS, d); keyOut (path, s, f, inL); feeds.push_back ({ d, f, (int) (N + k) });
        }
        create (*D, path, H, 0); for (size_t k = 0; k < listens.size(); ++k) if (auto& l = listens[k]; l.keys()) op_set_keys (path.eng, P->inputs[k], l.door ? l.door->q : keys);
        for (auto& [s, f, i] : feeds) { auto& n = ses.nodes[(size_t) s]; n.lead = n.parent < 0 ? op_node_lead (path.eng, f) : 0; P->lead = std::max<int64_t> (P->lead, n.lead); }
        create (*D, ses, S, workers);
        // Assez long pour le plus lointain des départs : `cue` en prévoit à la mesure des plugins à latence.
        for (auto& [s, f, i] : feeds) { void* r = op_ring_create ((int) std::max<int64_t> (8 * S + 2 * P->lead, 65536)); P->rings[i] = r; op_set_ring (ses.eng, s, r); op_set_ring (path.eng, f, r); }
        if (fadeIn) for (size_t k = 0; k < listens.size(); ++k) op_set_gain (path.eng, P->inputs[k], listens[k].db, 0);       // 50 ms, à partir du premier bloc
        P->live = std::move (live); return P;
    }
    void create (Doc& D, Graph& g, int block, int w) {
        auto& fx = D.fx; auto& src = D.src;
        g.ctx.base.periodMs = 1000.0 * block / sr; g.ctx.base.rt = ! offline; if (gHosts) g.ctx.base.wakeMs = gHosts->wakeMs; g.ctx.base.budgetMs = offline || ! gHosts ? 0 : block == H ? 0.6 * g.ctx.base.periodMs : 1000.0 * (double) ahead / sr / 2; g.ctx.plugs = &D.owned;
        for (size_t i = 0; i < g.nodes.size(); ++i) { g.nodes[i].fx = nullptr; g.nodes[i].num_fx = 0; if (g.from[i] >= 0) { auto& f = fx[(size_t) g.from[i]]; g.nodes[i].fx = f.data(); g.nodes[i].num_fx = (int) f.size(); g.nodes[i].meter = D.meters[(size_t) g.from[i]]; g.nodes[i].meter_pre = D.plan.nodes[(size_t) g.from[i]].kind == OP_MASTER; } }
        OPConfig c {}; c.sr = sr; c.block = block; c.workers = w; c.spin = 1000; c.offline = offline; c.nodes = g.nodes.data(); c.num_nodes = (int) g.nodes.size(); c.sends = g.sends.data(); c.num_sends = (int) g.sends.size();
        c.sources = src.data(); c.num_sources = (int) src.size(); c.sinc = op_sinc_table (best, &c.sinc_len, &c.sinc_inc); c.ctx = &g.ctx; c.process = sessionProcess; c.thread_start = threadStart; c.thread_stop = threadStop; c.ear = ear;
        g.eng = op_create (&c); op_set_map (g.eng, map);
    }

    // ---------------- le fil de la session
    int64_t preroll() const { return (int64_t) op_preroll (pair->ses.eng) * S; }
    // ---- les longs fichiers (disk.rs) : demandés d'avance, sur la timeline telle qu'elle est prévue. `asked*` : jusqu'où c'est fait.
    static constexpr int kPeek = 4096; int64_t askedS = INT64_MIN, askedP = INT64_MIN; double coldSince = 0;
    int64_t look() const { return (int64_t) ((offline ? 8 : 2) * sr); }
    // En lecture, deux morceaux par bloc au plus : après un geste, tout redemander d'un coup prendrait le temps de calculer ce qui presse (et `warm` a déjà demandé le début).
    void peek (const Graph& g, int64_t& to) { if (! g.eng) return; int k = 0; for (to = std::max (to, written); to < written + look() && (offline || k < 2); to += kPeek, ++k) op_prefetch (g.eng, nullptr, to, kPeek); }
    void peekAgain() { askedS = askedP = INT64_MIN; }
    // Ce qu'un départ à `t` va lire d'abord : combien de pages manquent (et elles sont demandées).
    int cold (int64_t t) const {
        if (! pair) return 0; void* m = op_map_create(); OPSeg s = seg; s.clock = 0; s.time = t; s.playing = 1; op_map_push (m, &s); int k = 0;
        for (int64_t c = 0; c < (int64_t) (0.35 * sr); c += kPeek) k += op_prefetch (pair->ses.eng, m, c, kPeek) + op_prefetch (pair->path.eng, m, c, kPeek);
        op_map_destroy (m); return k;
    }
    // Un geste attend que ses premiers sons soient là, au plus 400 ms : ce qui joue continue pendant ce temps.
    bool warm (int missing) {
        const double t = ticksToMs (mach_absolute_time()); if (missing == 0 || offline) { coldSince = 0; return true; }
        if (coldSince == 0) coldSince = t; if (t - coldSince < 400) return false; coldSince = 0; return true;
    }
    // Un geste qu'on doit entendre tout de suite : ce qui était prêt d'avance est refait à partir de `clock`.
    // `paced` (l'app) : l'avance d'un départ est le temps MESURÉ qu'il faut pour refaire ce que les plugins retiennent, une fois et demie.
    // Un bloc joué coûte bien plus qu'un bloc à l'arrêt (CHENE : 2,2 ms contre 0,5) : chacun sa moyenne. Le premier départ n'a rien mesuré : quatre fois l'arrêt.
    bool paced = false;
    struct Cost { double ms = 0; long n = 0; void add (double x) { ms += std::max (0.05, 1.0 / (double) ++n) * (x - ms); } } still, moving;
    double serveMs() const { return moving.n ? moving.ms : still.ms; }
    int64_t slack (bool playing) const { const double ms = ! playing ? still.ms : moving.n ? std::max (moving.ms, still.ms) : 4 * still.ms; return paced ? std::max (margin, (int64_t) (1.5 * ms * (double) (preroll() / S + 2) * sr / 1000)) : margin; }
    int64_t cue (int64_t time, bool playing) {
        const int64_t c = (now.load() + H + pair->lead + (offline ? 0 : slack (playing)) + S - 1) / S * S;
        seg.clock = c; seg.playing = playing; seg.time = time < 0 ? op_map_time (map, c, nullptr) : time; op_map_push (map, &seg); maps.push_back (c);
        const int64_t back = c - preroll();
        if (back < written) { for (auto& r : pair->rings) op_ring_rewind (r.second, c); written = back; }
        peekAgain(); if (! playing) cold (seg.time); return c;
    }
    // Une boucle qui change ne refait rien : elle vaut à partir de ce qui n'est pas encore calculé.
    // Jamais avant le dernier geste posé : un départ encore à venir serait recouvert par l'arrêt qui le précède, et rien ne jouerait.
    // Sous 5 ms, chaque note serait relancée des dizaines de fois par bloc : le synthé d'Apple en plante.
    void loop (int64_t a, int64_t b) {
        if (b > a) b = std::max (b, a + (int64_t) (0.005 * sr));
        const int64_t h = std::max (written + preroll(), seg.clock); int32_t playing = 0; seg.time = op_map_time (map, h, &playing); seg.clock = h; seg.playing = playing; seg.loop_in = a; seg.loop_out = b; op_map_push (map, &seg); maps.push_back (h); peekAgain();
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
    std::atomic<int64_t> swapAt { 0 }, transPos { 0 }, limit { 0 }; std::atomic<bool> swapEdit { false };
    // Ce qui est demandé, dans l'ordre : écouter, ne plus écouter, passer à un autre état du projet.
    struct Ask { bool on; Listen l; std::shared_ptr<Doc> doc {}; }; std::deque<Ask> asked; bool on = false, edit = false; long edits = 0, touched = 0, twice = 0; int64_t needS = INT64_MIN; std::atomic<int64_t> needP { INT64_MIN };      // jusqu'où le neuf se sert encore de l'ancien
    void change (std::shared_ptr<Doc> d) { if (! asked.empty() && asked.back().doc && asked.size() == 1) asked.back().doc = std::move (d); else asked.push_back ({ true, {}, std::move (d) }); }     // le dernier état l'emporte
    bool busy() const { return step != rest || ! asked.empty(); }
    // Ce qui était live et ne le sera plus, plus les doubles de ce qui le reste : tout ce que le nouveau trajet lit.
    std::unique_ptr<Graph> buildTransit (Pair& a, Pair& b) {
        auto& D = *a.doc; auto& plan = D.plan; auto g = std::make_unique<Graph>(); std::vector<int> in (plan.nodes.size(), -1); std::vector<std::pair<int, void*>> rings;
        for (size_t i = 0; i < in.size(); ++i) if (a.live[i]) {
            if (b.live[i]) for (size_t k = 0; k < b.ses.nodes.size(); ++k) { if (b.ses.nodes[k].key == realKey (D.slot[i]) + 1) in[i] = g->put (b.ses.nodes[k], -1); }
            else { auto n = plan.nodes[i]; n.key = realKey (D.slot[i]); in[i] = g->put (n, (int) i); }
            if (b.rings.count ((int) i)) rings.push_back ({ in[i], b.rings[(int) i] });
        }
        for (size_t i = 0; i < in.size(); ++i) if (a.live[i]) {
            if (! b.live[i] && plan.nodes[i].parent >= 0) g->nodes[(size_t) in[i]].parent = in[(size_t) plan.nodes[i].parent];
            OPNode f {}; f.kind = OP_FEED; f.parent = in[i]; f.speed = 1; rings.push_back ({ g->put (f, -1), a.rings[(int) i] });
        }
        for (size_t k = 0; k < plan.sends.size(); ++k) {
            const auto s = plan.sends[k]; const int id = (int) (in.size() + k); const bool from = a.live[(size_t) s.from], to = a.live[(size_t) s.to];
            if (from && ! b.live[(size_t) s.from]) {
                if (s.key > 0 && b.live[(size_t) s.to]) { const int d = g->put (keyDouble (D, s), -1); keyIn (*g, s, in, d); rings.push_back ({ d, b.rings[id] }); }
                else lay (*g, s, in);
            } else if (! from && to && s.key > 0 && ! b.live[(size_t) s.to]) { const int f = g->put (keyFeed(), -1); keyOut (*g, s, f, in); rings.push_back ({ f, a.rings[id] }); }
        }
        if (g->nodes.empty()) { OPNode m {}; m.kind = OP_MASTER; m.parent = -1; m.speed = 1; g->put (m, -1); }      // l'écoute n'avait aucun nœud à elle (après le Main) : rien ne s'en va
        create (D, *g, H, 0); for (auto& [i, r] : rings) op_set_ring (g->eng, i, r);
        return g;
    }
    // Témoin des bancs : sans rien transmettre, la bascule doit s'entendre.
    const bool amnesia = getenv ("OP_NO_ADOPT") != nullptr;
    void adopt (Graph& d, Graph& f, int64_t c) const { if (! amnesia) op_adopt (d.eng, f.eng, c, 0); }
    void begun (const std::vector<Listen>& l, bool fadeIn, std::shared_ptr<Doc> D) {
        auto job = [this, l, fadeIn, D] { next = build (D, l, fadeIn); if (! on) trans = buildTransit (*pair, *next); if (edit) { int32_t a = 0, b = 0; touched += op_morph_prepare (next->ses.eng, pair->ses.eng, &a); touched += op_morph_prepare (next->path.eng, pair->path.eng, &b); twice += a + b; } };
        if (offline) job(); else work = std::async (std::launch::async, job);
        step = building;
    }
    void shut (const Listen& l, bool off) { op_midi_in_mute (l.door ? l.door->q : keys, off); (l.door ? l.door->open : keysOn).store (! off); }
    // Ce que l'app veut entendre, entier : la différence avec ce qui s'écoute devient des demandes, une fois la précédente finie. Une écoute dont le
    // nœud n'est pas (encore) dans le projet attend. `*main` : le Main du projet en place.
    std::vector<Listen> want; std::atomic<bool> unsettled { false }, stated { false };      // stated : quelqu'un tient cet ensemble (le banc, lui, demande une écoute à la fois)
    bool resolve (Listen& l) const {
        auto& plan = doc->plan; l.node = -1;
        if (l.name == "*main") { for (size_t i = 0; i < plan.nodes.size() && l.node < 0; ++i) if (plan.nodes[i].kind == OP_MASTER) l.node = (int) i; } else l.node = doc->find (l.name);
        if (l.node < 0) return false;
        const auto& n = plan.nodes[(size_t) l.node]; if (l.group && (n.kind != OP_GROUP || n.loop_out > n.loop_in || n.duration >= 1e5)) return false;
        l.name = plan.names[(size_t) l.node]; l.slot = doc->slot[(size_t) l.node]; return true;
    }
    void settle() {
        if (! stated.load() || ! unsettled.exchange (false)) return;
        std::vector<Listen> w; { std::lock_guard<std::mutex> g (wantLock); w = want; } w.erase (std::remove_if (w.begin(), w.end(), [&] (auto& l) { return ! resolve (l); }), w.end());
        auto has = [] (const std::vector<Listen>& v, const Listen& l) { return std::any_of (v.begin(), v.end(), [&] (auto& y) { return inputKey (y) == inputKey (l); }); };
        for (auto& y : pair->listens) if (! has (w, y)) asked.push_back ({ false, y });
        for (auto& l : w) if (! has (pair->listens, l)) asked.push_back ({ true, l });
        for (size_t k = 0; k < pair->listens.size(); ++k) for (auto& l : w) if (auto& y = pair->listens[k]; inputKey (y) == inputKey (l) && y.db != l.db) { y.db = l.db; op_set_gain (pair->path.eng, pair->inputs[k], l.db, 0); }
    }
    void toggle() {
        if (step == rest) {
            if (asked.empty()) settle();
            if (asked.empty() || (trash.valid() && trash.wait_for (std::chrono::seconds (0)) != std::future_status::ready)) return;
            if (trash.valid()) trash.get();
            auto l = pair->listens; auto [o, x, D] = asked.front(); asked.pop_front(); on = o; edit = D != nullptr;
            if (edit) {
                auto to = l; for (auto& y : to) if (y.slot) y.node = D->find (y.name);
                const bool gone = std::any_of (to.begin(), to.end(), [] (auto& y) { return y.slot && y.node < 0; }); bool leaves = gone;
                if (! gone) { const auto live = liveOf (*D, to); for (size_t i = 0; i < pair->live.size() && ! leaves; ++i) if (pair->live[i]) { const int k = D->find (doc->plan.names[i]); leaves = k < 0 || ! live[(size_t) k]; } for (size_t k = 0; k < live.size() && ! leaves; ++k) if (live[k]) { const int i = doc->find (D->plan.names[k]); leaves = i >= 0 && ! pair->live[(size_t) i]; } }
                // Quelque chose quitte le trajet en direct, ou y entre : seule la bascule sait faire passer un nœud. On n'écoute plus, on change, on réécoute.
                if (leaves) { for (size_t k = to.size(); k-- > 0;) if (! to[k].slot || to[k].node >= 0) asked.push_front ({ true, to[k] }); asked.push_front ({ true, {}, D }); for (auto& y : l) asked.push_front ({ false, y }); return; }
                begun (to, false, D); return;
            }
            if (x.slot) { x.node = doc->find (x.name); if (x.node < 0) return; }
            if (on) l.push_back (x); else l.erase (std::remove_if (l.begin(), l.end(), [x = x] (auto& y) { return inputKey (y) == inputKey (x); }), l.end());
            if (l.size() == pair->listens.size()) return;
            if (! on) for (size_t k = 0; k < pair->listens.size(); ++k) if (inputKey (pair->listens[k]) == inputKey (x)) { if (x.keys()) shut (pair->listens[k], true); else op_set_gain (pair->path.eng, pair->inputs[k], -96, 0); }
            mark = now.load() + (int64_t) (sr * 0.05) + 2 * H + pair->lead;       // les plugins rendent d'abord ce qu'ils retiennent de l'entrée
            begun (l, on, doc);
        }
        if (step == building) {
            if (work.valid()) { if (work.wait_for (std::chrono::seconds (0)) != std::future_status::ready) return; work.get(); }
            if (on) {
                if (written < now.load() + std::min<int64_t> (4 * H, H + ahead)) return;     // pas assez d'avance : au tour suivant. `serve` n'en donne jamais plus que H + ahead.
                if (edit) { int k = 0; for (int64_t c = written; c < written + (int64_t) (0.25 * sr); c += kPeek) k += op_prefetch (next->ses.eng, map, c, kPeek) + op_prefetch (next->path.eng, map, c, kPeek); if (! warm (k)) return; }
                needS = INT64_MIN; needP.store (INT64_MIN);
                if (edit && ! amnesia) { setRole (1); needS = op_morph (next->ses.eng, pair->ses.eng, written, 16); setRole (0); } else { adopt (next->ses, pair->ses, written); adopt (next->path, pair->ses, written); }
                swapEdit.store (edit);
                swapAt.store (written); swapTrans.store (nullptr); swapTo.store (&next->path, std::memory_order_release);
                for (auto& l : next->listens) if (l.keys()) shut (l, false);
                old = std::move (pair); pair = std::move (next); doc = pair->doc; step = waitW; peekAgain(); if (edit && ! seg.playing) cold (seg.time);
            } else step = fading;
        }
        if (step == fading && now.load() >= mark) {
            limit.store (written, std::memory_order_release); transPos.store (INT64_MIN); swapAt.store (INT64_MIN); swapEdit.store (false); swapTrans.store (trans.get()); swapTo.store (&next->path, std::memory_order_release); step = transit; return;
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
        if (edit && (written < needS || now.load() < needP.load() + H)) return;               // l'ancien s'éteint encore dans le neuf
        if (edit) op_morph_end (pair->ses.eng);
        for (auto& r : old->rings) gone += op_ring_missed (r.second);
        if (edit) ++edits; unsettled.store (true);
        log.push_back (edit ? "{\"edited\":" + std::to_string (swapAt.load()) + "}" : "{\"toggled\":" + std::to_string (on) + ",\"clock\":" + std::to_string (on ? swapAt.load() : now.load()) + "}");
        auto drop = [o = old.release(), t = trans.release()] { delete o; delete t; }; if (offline) drop(); else trash = std::async (std::launch::async, drop);
        step = rest;
    }
    std::vector<float> sl, srr; struct Late { int64_t clock; double ms, slack; }; std::vector<Late> lates; double worstServe = 0; double stallMs = 0; long stalls = 0;
    void serve (const std::atomic<bool>* quit = nullptr) {
        sl.resize ((size_t) S); srr.resize ((size_t) S);
        while (written < now.load() + H + ahead && ! (quit && quit->load())) {
            if (step == transit && transPos.load (std::memory_order_acquire) == written) return;      // rejoint : `toggle` prend la main
            peek (pair->ses, askedS); peek (pair->path, askedP);
            const int64_t room = written - now.load(); const uint64_t t0 = mach_absolute_time(); setRole (1); op_process (pair->ses.eng, written, sl.data(), srr.data(), 0); setRole (0);
            if (const double ms = ticksToMs (mach_absolute_time() - t0); ! offline) { worstServe = std::max (worstServe, ms); (seg.playing ? moving : still).add (ms); if (ms > 1000.0 * S / sr && lates.size() < 200) lates.push_back ({ written, ms, 1000.0 * (double) room / sr }); }
            written += S; if (step == transit) limit.store (written, std::memory_order_release);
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
    int groupNode (int k) const { auto& plan = doc->plan; if (k < 0) return -1; for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_GROUP && k-- == 0) return (int) i; return -2; }
    // Temps réel : l'état suivant est ouvert par le fil principal, puis rendu ici.
    std::mutex wantLock; std::deque<std::string> wanted; std::deque<std::shared_ptr<Doc>> ready;
    void collect() { std::lock_guard<std::mutex> g (wantLock); while (! ready.empty()) { change (ready.front()); ready.pop_front(); } }
    std::vector<double> openMs; std::shared_ptr<Doc> newest; bool restate = true; long restated = 0;
    bool prepareNext() {          // fil principal
        std::string f; { std::lock_guard<std::mutex> g (wantLock); if (wanted.empty()) return false; f = wanted.front(); wanted.pop_front(); }
        const uint64_t t = mach_absolute_time(); auto D = open (juce::File::getCurrentWorkingDirectory().getChildFile (f), newest); openMs.push_back (ticksToMs (mach_absolute_time() - t)); if (! D) return true;
        newest = D; std::lock_guard<std::mutex> g (wantLock); ready.push_back (D); return true;
    }
    void more (const Event& e, int64_t&) {
        auto& w = e.w; Listen l { groupNode (w.size() > 1 ? atoi (w[1].c_str()) : 0), w.size() > 2 ? atoi (w[2].c_str()) : 0, w.size() > 3 ? atoi (w[3].c_str()) : 1 }; if (w.size() > 2 && w[2] == "keys") l.count = 0; if (l.node >= 0) { l.name = doc->plan.names[(size_t) l.node]; l.slot = doc->slot[(size_t) l.node]; }
        // Pannes d'un plugin isolé, et main sur sa fenêtre : `kill HÔTE` | `crash RANG` | `hang RANG` | `touch RANG RÉGLAGE VALEUR` | `editor RANG` (sa fenêtre, jamais montrée) (rang : dans `names`).
        if (gHosts && (w[0] == "kill" || w[0] == "crash" || w[0] == "hang" || w[0] == "touch" || w[0] == "editor") && w.size() > 1) {
            const size_t k = (size_t) atoi (w[1].c_str()); if (w[0] == "kill") { gHosts->killHost ((int) k); return; }
            if (k < doc->owned.size()) if (auto* r = dynamic_cast<Remote*> (doc->owned[k].p.get())) { if (w[0] == "editor") gHosts->poke (*r, kEditor, 1, 0); else if (w[0] != "touch") gHosts->sabotage (*r, w[0] == "crash" ? 1 : 2); else if (w.size() > 3) gHosts->poke (*r, kTouch, atoi (w[2].c_str()), (float) atof (w[3].c_str())); }
            return;
        }
        if (w[0] == "edit") { if (offline) { prune(); if (auto D = open (juce::File::getCurrentWorkingDirectory().getChildFile (w[1]), ! asked.empty() && asked.back().doc ? asked.back().doc : doc)) change (D); } else { std::lock_guard<std::mutex> g (wantLock); wanted.push_back (w[1]); } return; }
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
            if (swapEdit.load() && ! amnesia) { op_set_input (p->eng, in); needP.store (op_morph (q->eng, p->eng, c, 0)); } else adopt (*q, *p, c);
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

#ifndef OP_EMBED
// `--meters=1` : un vu-mètre à chaque plugin et à chaque bus, tous allumés, lus comme par l'interface. `--meters=0` : posés, éteints.
struct BenchTaps : Taps {
    std::map<juce::String, void*> all; bool on = false; double sum = 0;
    void* meter (const juce::String& k) override { auto& m = all[k]; if (! m) { m = op_meter_create(); op_meter_on (m, on); } return m; }
    void* stem (const juce::String& k) override { return meter (k); }
    void* ear (const juce::String&) override { return this; }
    void read (int64_t now) { for (auto& [k, m] : all) sum += op_meter_read (m, now, 12000); }
    static void hear (void* t, int32_t, float, const float* const*, int32_t) { std::atomic_signal_fence (std::memory_order_seq_cst); juce::ignoreUnused (t); }
};
static int session (std::map<std::string, std::string>& a, const std::vector<std::string>& pos) {
    auto opt = [&] (const char* k, double d) { return a.count (k) ? atof (a[k].c_str()) : d; };
    const std::string device = a.count ("device") ? a["device"] : "offline"; const bool offline = device == "offline", counting = a.count ("count-allocs");
    const int H = (int) opt ("block", 32), S = (int) opt ("session-block", 512), nin = std::max (2, (int) opt ("inputs", 8)); const double sr = opt ("sr", 48000), seconds = opt ("seconds", 5), period = 1000.0 * H / sr;
    if (S % H) { fprintf (stderr, "bloc de session non multiple\n"); return 2; }
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread(); juce::ScopedNoDenormals nd;
    juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm);

    std::vector<Event> script;
    for (auto& s : juce::StringArray::fromTokens (a["script"], ";", "")) { Event e; auto w = juce::StringArray::fromTokens (s.trim(), " ", ""); if (w.size() < 2) continue; e.at = atol (w[0].toRawUTF8()); for (int i = 1; i < w.size(); ++i) e.w.push_back (w[i].toStdString()); script.push_back (e); }
    if (counting) malloc_logger = onMalloc;
    // `--isole=G` : les plugins s'ouvrent dans G hôtes. `--back=N` (hors ligne) : N blocs de silence avant qu'un plugin relancé ne revienne.
    os_workgroup_interval_t wgi = ! offline && opt ("interval", 1) != 0 ? AudioWorkIntervalCreate ("op-carte", OS_CLOCK_MACH_ABSOLUTE_TIME, nullptr) : nullptr; mach_port_t wgPort = MACH_PORT_NULL;
    if (const int g = (int) opt ("isole", 0)) {
        if (wgi && opt ("host-wg", 0) != 0) os_workgroup_copy_port (wgi, &wgPort);
        char exe[4096]; uint32_t len = sizeof exe; _NSGetExecutablePath (exe, &len); gHosts = std::make_unique<Hosts> (exe, g, sr, S, ! offline, wgPort, opt ("hang-ms", offline ? 20000 : 1500)); gHosts->wakeMs = opt ("wake", 1); gHosts->backAfter = offline ? (int) opt ("back", 20) : -1;
    }
    Session x (sr, H, S, offline, (int) opt ("workers", 6)); const int inLat = (int) opt ("inlat", 64) + H, outLat = (int) opt ("outlat", 96) + H; x.delay = inLat + outLat; x.outLat = outLat;
    if (a.count ("ahead")) x.ahead = (int64_t) opt ("ahead", 2) * S; x.stallMs = opt ("stall-ms", 0);
    if (a.count ("midi-log")) gMidiLog = fopen (a["midi-log"].c_str(), "w");
    x.restate = opt ("restate", 1) != 0; if (a.count ("best")) x.best = opt ("best", 1) != 0;
    static BenchTaps taps; if (a.count ("meters")) { taps.on = opt ("meters", 1) != 0; x.taps = &taps; x.ear = BenchTaps::hear; }
    x.formats = &fm; x.doc = x.newest = x.open (juce::File::getCurrentWorkingDirectory().getChildFile (pos[1]), nullptr); if (! x.doc) return 2;
    x.begin(); auto& plan = x.doc->plan;
    std::vector<Listen> listens; std::vector<int> groups; for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_GROUP) groups.push_back ((int) i);
    for (auto& s : juce::StringArray::fromTokens (a["listen"], ",", "")) { auto w = juce::StringArray::fromTokens (s, ":", ""); if (w.size() < 2 || w[0].getIntValue() >= (int) groups.size()) { fprintf (stderr, "--listen : pas de groupe %s\n", w[0].toRawUTF8()); return 2; } listens.push_back ({ w[0].getIntValue() < 0 ? -1 : groups[(size_t) w[0].getIntValue()], w[1].getIntValue(), w[1] == "keys" ? 0 : w.size() > 2 ? w[2].getIntValue() : 1 }); }

    for (auto& l : listens) if (l.node >= 0) { l.name = plan.names[(size_t) l.node]; l.slot = x.doc->slot[(size_t) l.node]; }
    x.pair = x.build (x.doc, listens); x.livePath = &x.pair->path; x.keysOn = x.pair->hasKeys(); x.played.reserve (4096);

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
    auto drive = [&] (const std::atomic<bool>* quit) { x.collect(); while (due() && ! x.busy()) { x.run_event (script[next]); ++next; x.toggle(); } x.toggle(); x.serve (quit); x.toggle(); x.finishRec(); hurry.store (x.busy()); };

    static pthread_mutex_t witness = PTHREAD_MUTEX_INITIALIZER;      // témoin : l'espion doit voir ces trois-là
    // Les touches : `--keys=HORLOGE:NOTE:DURÉE,…`. Le joueur joue EXACTEMENT avec ce qu'il entend sortir de la carte à cette horloge.
    struct Press { int64_t at; uint8_t a, b, c; }; std::vector<Press> press; size_t np = 0;
    for (auto& s : juce::StringArray::fromTokens (a["keys"], ",", "")) { auto w = juce::StringArray::fromTokens (s, ":", ""); if (w.size() < 3) continue; const int64_t t = w[0].getLargeIntValue() + x.outLat; const auto p = (uint8_t) w[1].getIntValue(); press.push_back ({ t, 0x90, p, 100 }); press.push_back ({ t + w[2].getLargeIntValue(), 0x80, p, 0 }); }
    std::stable_sort (press.begin(), press.end(), [] (auto& p, auto& q) { return p.at < q.at; });
    int xruns = -1; std::vector<double> xrunAt; long onE = 0; struct Slow { long clock; double wall, cpu, before, rec, eng, plug, after; long faults; int worst; double worstPc; CoreCounts k; uint64_t when; }; long f0 = 0; std::vector<Slow> slow; slow.reserve (4096); const double slowPc = opt ("slow", 100);      // blocs hors budget : durée, et part vraiment calculée
    std::vector<double> pct; long late = 0, m0 = 0; double cores = 0, hostCores = 0;
    if (offline) { threadStart (&x.pair->path.ctx, -1); while (x.now.load() < total) { drive (nullptr); for (; np < press.size() && press[np].at < x.now.load(); ++np) x.key (press[np].at, press[np].a, press[np].b, press[np].c); block(); } threadStop (&x.pair->path.ctx, -1); }
    else {
        pct.reserve ((size_t) (total / H) + 8); std::atomic<bool> quit { false }, done { false }; std::atomic<uint32_t> tick { 0 }; std::atomic<long> nextAt { script.empty() ? LONG_MAX : script[0].at };
        x.pair->ses.ctx.base.rt = false; threadStart (&x.pair->ses.ctx, -1); x.serve(); threadStop (&x.pair->ses.ctx, -1); x.pair->ses.ctx.base.rt = true;
        std::thread driver ([&] { threadStart (&x.pair->ses.ctx, -1); setRole (0);
            while (! quit.load()) { const uint32_t t = tick.load(); drive (&quit); nextAt.store (next < script.size() ? script[next].at : LONG_MAX); if (x.written >= x.now.load() + H + x.ahead && (! due() || x.busy())) waitChangeShared (tick, t, 0, kWait); }
            threadStop (&x.pair->ses.ctx, -1); });
        const uint64_t per = msToTicks (period); const long warm = (long) (sr / 2) / H * H; double c0 = 0, w0 = 0;
        // Comme une vraie carte : l'échéance de chaque bloc est annoncée au système (--interval=0 : sans, pour comparer).
        int wgErr = 0; double h0 = 0;
        uint64_t last = 0;
        auto one = [&] (uint64_t at) {      // un rappel de la carte, vraie ou simulée
                const uint64_t t0 = mach_absolute_time(); const long c = (long) x.now.load(); const bool on = c >= warm;
                if (on && w0 == 0) { w0 = ticksToMs (t0); c0 = cpuOf (getpid()); if (gHosts) h0 = gHosts->cpu(); m0 = x.missed(); if (counting) count (true); if (a.count ("witness")) { void* volatile keepIt = malloc (77); free (keepIt); pthread_mutex_lock (&witness); pthread_mutex_unlock (&witness); (void) ::write (-1, "", 0); } }
                if (on && last && t0 - last > per * 3 / 2) ++late; last = t0;
                x.stamp (at); const CoreCounts k0 = counts(); const uint64_t u0 = clock_gettime_nsec_np (CLOCK_THREAD_CPUTIME_ID); block(); const uint64_t u1 = clock_gettime_nsec_np (CLOCK_THREAD_CPUTIME_ID), t1 = mach_absolute_time(); if (on) { pct.push_back (100.0 * (double) (t1 - t0) / (double) per); const CoreCounts k1 = counts(); onE += k1.c[1].cyc - k0.c[1].cyc > k1.c[0].cyc - k0.c[0].cyc; }
                auto pc = [&] (uint64_t t) { return 100.0 * (double) t / (double) per; };
                if (on && pct.back() > slowPc && slow.size() < slow.capacity()) { CoreCounts k = counts(); for (int q = 0; q < 2; ++q) { k.c[q].ins -= k0.c[q].ins; k.c[q].cyc -= k0.c[q].cyc; k.c[q].user -= k0.c[q].user; k.c[q].sys -= k0.c[q].sys; } slow.push_back ({ c, 100.0 * (double) (t1 - t0) / (double) per, (double) (u1 - u0) / 1.0e4 / period, pc (x.ph[0] - t0), pc (x.ph[1] - x.ph[0]), pc (x.ph[2] - x.ph[1]), pc (x.ph[3]), pc (t1 - x.ph[2]), pageFaults() - f0, tlWorstId, pc (tlWorst), k, (uint64_t) time (nullptr) }); f0 = pageFaults(); }
                if (hurry.load() || c / S != (c + H) / S || c + H >= nextAt.load()) { tick.fetch_add (1); wakeShared (tick, kWait); }
        };
        auto ended = [&] { count (false); { const double w = (ticksToMs (mach_absolute_time()) - w0) / 1000; cores = (cpuOf (getpid()) - c0) / w; if (gHosts) hostCores = (gHosts->cpu() - h0) / w; } done.store (true); };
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
        for (int turn = 0; ! done.load(); ++turn) if (! x.prepareNext()) { x.prune(); if (taps.on && turn % 33 == 0) taps.read (x.now.load()); usleep (1000); } else { tick.fetch_add (1); wakeShared (tick, kWait); }
        rt.join(); player.join(); quit.store (true); tick++; wakeShared (tick, kWait); driver.join(); if (wgErr) { fprintf (stderr, "intervalle audio refusé : %d\n", wgErr); return 4; }
    }
    const long missed = x.missed() - m0; malloc_logger = nullptr; x.finishRec (true);
    if (getenv ("OP_STREAM_STATS")) { int64_t d[4]; op_stream_stats (d); fprintf (stderr, "disque : %.1f Mo, %lld pages, %lld refus, %lld muettes\n", (double) d[0] / 1e6, d[1], d[2], d[3]); }
    printf ("{\"live_block\":%d,\"session_block\":%d,\"live_nodes\":%zu,\"session_nodes\":%zu,\"plugins\":%zu,\"lead\":%lld,\"delay\":%lld,\"feed_missed\":%ld,\"rms\":%.6f", H, S, x.pair->path.nodes.size(), x.pair->ses.nodes.size(), x.doc->owned.size(), (long long) x.pair->lead, (long long) x.delay, missed, std::sqrt (energy / (2.0 * (double) total)));
    if (! pct.empty()) { std::sort (pct.begin(), pct.end()); auto q = [&] (double f) { return pct[(size_t) std::min ((double) pct.size() - 1, f * (double) pct.size())]; }; long over = 0; for (double p : pct) over += p > 100;
        printf (",\"budget_ms\":%.3f,\"blocks\":%zu,\"p50\":%.1f,\"p99\":%.1f,\"p999\":%.1f,\"max\":%.1f,\"over_budget\":%ld,\"late_callbacks\":%ld,\"stalls\":%ld,\"cores\":%.3f", period, pct.size(), q (.5), q (.99), q (.999), pct.back(), over, late, x.stalls, cores); }
    auto pc = [&] (uint64_t t) { return 100.0 * (double) t / (double) msToTicks (period); };
    printf (",\"xrun_at\":["); for (size_t i = 0; i < xrunAt.size(); ++i) printf ("%s%.3f", i ? "," : "", xrunAt[i]); printf ("]");
    printf (",\"xruns\":%d,\"on_e\":%ld,\"blocks\":%zu,\"names\":[", xruns, onE, pct.size()); for (size_t i = 0; i < x.doc->owned.size(); ++i) printf ("%s\"%s\"", i ? "," : "", x.doc->owned[i]->getName().toRawUTF8());
    printf ("],\"latencies\":["); for (size_t i = 0; i < x.doc->owned.size(); ++i) printf ("%s%d", i ? "," : "", x.doc->owned[i]->getLatencySamples());
    printf ("],\"slow\":["); for (size_t i = 0; i < slow.size(); ++i) { auto& q = slow[i]; printf ("%s[%ld,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%.1f,%ld,%d,%.1f,%llu,%llu,%.1f,%.1f,%llu,%llu,%llu]", i ? "," : "", q.clock, q.wall, q.cpu, q.before, q.rec, q.eng, q.plug, q.after, q.faults, q.worst, q.worstPc, q.k.c[0].ins, q.k.c[0].cyc, pc (q.k.c[0].user + q.k.c[1].user), pc (q.k.c[0].sys + q.k.c[1].sys), q.k.c[1].ins, q.k.c[1].cyc, q.when); } printf ("]");
    if (gMidiLog) fclose (gMidiLog);
    { double worst = 0; for (double v : x.openMs) worst = std::max (worst, v); x.newest = x.doc; x.old.reset(); x.prune(); std::set<juce::AudioPluginInstance*> all; for (auto& d : x.docs) for (auto& [id, q] : d->open) all.insert (q.p.get());
      printf (",\"edits\":%ld,\"touched\":%ld,\"twice\":%ld,\"open_ms\":%.1f,\"docs\":%zu,\"instances\":%zu", x.edits, x.touched, x.twice, worst, x.docs.size(), all.size()); }
    if (a.count ("meters")) printf (",\"meters\":%zu,\"meters_sum\":%.3f", taps.all.size(), taps.sum);
    if (counting) printf (",\"alloc_engine\":%ld,\"alloc_plugin\":%ld", gAllocEngine.load(), gAllocPlugin.load());
    if (auto f = (void (*) (long*)) dlsym (RTLD_DEFAULT, "spy_counts")) { long v[2]; f (v); printf (",\"locks\":%ld,\"file_io\":%ld", v[0], v[1]); }
    if (gHeldMax.load()) printf (",\"held\":%d,\"held_max\":%d", gHeld.load(), gHeldMax.load());
    printf (",\"worst_serve_ms\":%.2f,\"late_serves\":[", x.worstServe); for (size_t i = 0; i < x.lates.size(); ++i) printf ("%s[%lld,%.1f,%.1f]", i ? "," : "", (long long) x.lates[i].clock, x.lates[i].ms, x.lates[i].slack); printf ("]");
    if (gHosts) {
        printf (",\"calls\":["); { int k = 0; for (auto& q : x.doc->owned) if (auto* r = dynamic_cast<Remote*> (q.p.get())) printf ("%s[%.2f,%.2f,%.2f,%.2f,%ld,%ld,%ld]", k++ ? "," : "", r->worstMs, r->worstGo, r->worstIn, r->worstBack, r->worstCall, r->longs, r->calls); } printf ("]");
        printf (",\"host_cores\":%.3f,\"restated\":%ld,\"silent_calls\":[", hostCores, x.restated); int k = 0;
        for (auto& q : x.doc->owned) { auto* r = dynamic_cast<Remote*> (q.p.get()); printf ("%s%ld", k++ ? "," : "", r ? r->misses.load() : -1); }
        std::lock_guard<std::mutex> g (gHosts->got); printf ("],\"hosts\":["); k = 0; for (auto& s : gHosts->log) printf ("%s%s", k++ ? "," : "", s.c_str()); printf ("]");
    } else printf (",\"restated\":%ld", x.restated);
    // Ce que le clavier a écrit : ce qu'on ENTENDAIT quand la touche est partie, sur la timeline.
    printf (",\"played\":["); for (size_t i = 0; i < x.played.size(); ++i) { auto& p = x.played[i]; printf ("%s[%lld,%lld,%d,%d]", i ? "," : "", (long long) (p.clock - x.outLat), (long long) op_map_time (x.map, p.clock - x.outLat, nullptr), p.b[0], p.b[1]); }
    printf ("],\"maps\":["); for (size_t i = 0; i < x.maps.size(); ++i) printf ("%s%lld", i ? "," : "", (long long) x.maps[i]);
    printf ("],\"log\":["); for (size_t i = 0; i < x.log.size(); ++i) printf ("%s%s", i ? "," : "", x.log[i].c_str()); printf ("]}\n");
    if (keep) { FILE* f = fopen (a["out"].c_str(), "wb"); if (! f) return 7; for (long i = 0; i < total; ++i) { const float v[2] = { L[(size_t) i], R[(size_t) i] }; fwrite (v, 4, 2, f); } fclose (f); }
    return 0;
}
#endif
