// Un RENDU : le projet joué hors du temps, à côté de la lecture et sans rien lui prendre. Ses propres instances de plugins (elles vont
// à sa fréquence, et la lecture continue avec les siennes), sa propre horloge ; les sons déjà en mémoire, eux, sont partagés.
// Le graphe est celui de la lecture (session.h), sans anneaux ni trajet en direct : une sortie, le Main.
// Ouvrir et fermer une instance : fil principal, une par une (`open`, `close`). Tout le reste : le fil du rendu.
struct Bounce {
    static constexpr int kBlock = 512;
    Transport clock; Session x; std::shared_ptr<Doc> doc; std::vector<Doc::Open> mine; std::vector<char> tried; Graph g;
#if JUCE_PLUGINHOST_ARA
    std::unique_ptr<Bay> bay;                     // ses sources ARA à lui, relues de l'archive figée avec le projet
#endif

    Bounce (double rate, int workers, juce::AudioPluginFormatManager& fm) : x (rate, kBlock, kBlock, true, workers) {
        x.formats = &fm; x.transport = &clock; x.detach = false; x.ara = JUCE_PLUGINHOST_ARA; x.serials = 1 << 20;      // hors du compte des notes tenues : il est à la lecture
        x.lend = [this] (const PluginDef& d, const juce::String&) { return mine[(size_t) (&d - doc->plan.plugins.data())]; };
    }
    bool read (const juce::var& json, const juce::File& folder, const std::map<juce::String, juce::XmlElement>& states) {
        doc = x.read (json, folder, &states); if (doc) mine.resize (doc->plan.plugins.size()); return doc != nullptr;
    }
    int plugins() const { return (int) mine.size(); }
    // ---- fil principal
    void open (int k, Rack& rack) {
        const auto& d = doc->plan.plugins[(size_t) k]; juce::String err;
#if JUCE_PLUGINHOST_ARA
        if (d.ara) {
            if (! bay) { bay = std::make_unique<Bay> (rack.fm, &clock, x.sr, kBlock, true, [this] { return x.serials++; }); bay->time = { clock.bpm.load(), clock.num.load(), clock.den.load() }; }
            if (const auto no = bay->set (d.uid, *d.ara); no.isNotEmpty()) fprintf (stderr, "rendu sans la source ARA %s : %s\n", d.name.toRawUTF8(), no.toRawUTF8()); else mine[(size_t) k] = bay->lend (d, d.uid);
            return;
        }
#endif
        auto p = rack.make (d, x.sr, kBlock, err, clock, true);
        if (! p) { fprintf (stderr, "rendu sans %s : %s\n", d.name.toRawUTF8(), err.toRawUTF8()); return; }
        auto last = std::make_shared<std::array<float, 4>>(); last->fill (NAN); mine[(size_t) k] = { d.base, std::move (p), last, x.serials++ };
    }
    void fit() { x.fit (doc, nullptr); }
    // La plus longue queue annoncée ; une queue sans fin n'en est pas une.
    double tail() const { double t = 0; for (auto& m : mine) if (m.p) if (const double q = m.p->getTailLengthSeconds(); std::isfinite (q)) t = std::max (t, q); return t; }
    // Vrai : Melodyne analyse encore. À redemander jusqu'à faux, le fil principal rendu entre deux.
    bool analysing() {
#if JUCE_PLUGINHOST_ARA
        if (bay) { bay->tick ({}, {}); for (auto& [k, s] : bay->all) if (Bay::analysing (*s)) return true; }
#endif
        return false;
    }
    bool close() {                                // vrai : il en reste
        if (! mine.empty()) { mine.pop_back(); if (! mine.empty()) return true; }
#if JUCE_PLUGINHOST_ARA
        if (bay) { doc.reset(); x.docs.clear(); if (! bay->all.empty()) { const auto k = bay->all.begin()->first; bay->drop (k); } if (bay->closeOne()) return true; bay.reset(); }
#endif
        return false;
    }
    bool unread = false; int64_t seen = INT64_MIN;       // unread : le disque a refusé un morceau de son, le fichier rendu a un trou
    // ---- fil du rendu. `sink` reçoit tout ce qui sort, bloc par bloc ; faux : il abandonne.
    bool run (int64_t from, int64_t total, const std::function<bool (int64_t, float* const*, int)>& sink) {
        const auto& plan = doc->plan; std::vector<int> same (plan.nodes.size());
        for (size_t i = 0; i < plan.nodes.size(); ++i) { auto n = plan.nodes[i]; n.key = realKey (doc->slot[i]); same[i] = g.put (n, (int) i); }
        for (auto& s : plan.sends) Session::lay (g, s, same);
        // Comme un appui sur lecture : la timeline attend au départ pendant que les plugins à latence se remplissent, puis part.
        OPSeg seg {}; seg.clock = -(int64_t (1) << 40); seg.time = from; op_map_push (x.map, &seg); seg.clock = 0; seg.playing = 1; op_map_push (x.map, &seg);
        x.create (*doc, g, kBlock, x.workers); threadStart (&g.ctx.base, -1); setRole (0);
        auto refused = [&] { uint32_t n = 0; for (auto& s : doc->plan.sounds) if (s->stream) n += op_stream_failed (s->stream); return n; }; const uint32_t before = refused();
        std::vector<float> l (kBlock), r (kBlock); float* ch[2] = { l.data(), r.data() }; bool ok = true;
        for (int64_t at = -(int64_t) op_preroll (g.eng) * kBlock; ok && at < total; at += kBlock) {
            for (seen = std::max (seen, at); seen < at + x.look(); seen += Session::kPeek) op_prefetch (g.eng, nullptr, seen, Session::kPeek);
            setRole (1); op_process (g.eng, at, l.data(), r.data(), 0); setRole (0);
            if (at >= 0) { ok = sink (at, ch, (int) std::min<int64_t> (kBlock, total - at)); }
        }
        unread = refused() != before; threadStop (&g.ctx.base, -1); op_destroy (g.eng); g.eng = nullptr; doc.reset(); x.docs.clear(); return ok;
    }
};
