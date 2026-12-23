// Deux tailles de bloc dans le même graphe. Inclus par host.cpp.
//   op-proto split PROJET [SORTIE.wav] [--block=32] [--session-block=512] [--live-fx=lowpass|limiter|none] [--impulse=0]
//                  [--seconds=5] [--from=0] [--device=paced|real] [--stall-ms=X] [--count-allocs]
// Une entrée simulée traverse un groupe (le premier groupe de premier niveau du projet, ou un neuf) qui porte un plugin.
// Tout ce qui est en AVAL de l'entrée tourne au petit bloc, sur le fil de la carte, sans avance et sans rien attendre.
// Tout le reste — le contenu lu du groupe compris — tourne au gros bloc, en avance, sur ses propres fils.
// Avec SORTIE.wav : rendu déterministe (même graphe, mêmes anneaux, la session toujours servie d'abord).
#pragma once

struct Part { std::vector<OPNode> nodes; std::vector<OPSend> sends; std::vector<std::vector<OPFx>> fx; std::vector<int> from; Ctx ctx; void* eng = nullptr; };

static int split (std::map<std::string, std::string>& a, const std::vector<std::string>& pos) {
    auto opt = [&] (const char* k, double d) { return a.count (k) ? atof (a[k].c_str()) : d; };
    const bool offline = pos.size() > 2, real = a["device"] == "real", counting = a.count ("count-allocs");
    const int bl = (int) opt ("block", 32), bs = (int) opt ("session-block", 512); const double sr = 48000, seconds = opt ("seconds", 5), period = 1000.0 * bl / sr;
    if (bs % bl) return 2;
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread(); juce::ScopedNoDenormals nd;
    Plan plan; if (! loadPlan (plan, juce::File::getCurrentWorkingDirectory().getChildFile (pos[1]), true)) return 2;

    // --- le trajet en direct : l'entrée, et tout ce qu'elle atteint
    int master = 0, group = -1;
    for (size_t i = 0; i < plan.nodes.size(); ++i) if (plan.nodes[i].kind == OP_MASTER) master = (int) i;
    for (size_t i = 0; i < plan.nodes.size() && group < 0; ++i) if (plan.nodes[i].kind == OP_GROUP && ! plan.nodes[i].muted && plan.nodes[(size_t) plan.nodes[i].parent].kind >= OP_STEM) group = (int) i;
    if (group < 0 || a.count ("new-group")) { OPNode n {}; n.kind = OP_GROUP; n.parent = master; n.start = -1e5; n.duration = 2e5; n.speed = 1; group = addNode (plan, n); }
    const std::string lfx = a.count ("live-fx") ? a["live-fx"] : "lowpass";
    if (lfx != "none") { plan.plugins.push_back ({ lfx == "limiter" ? "AudioUnit:Effects/aufx,lmtr,appl" : "AudioUnit:Effects/aufx,lpas,appl", {}, lfx }); FxDef f; f.plugins = { (int) plan.plugins.size() - 1 }; plan.fx[(size_t) group].push_back (f); }
    std::vector<char> live (plan.nodes.size()); std::vector<int> todo { group };
    while (! todo.empty()) { const int i = todo.back(); todo.pop_back(); if (i < 0 || live[(size_t) i]) continue; live[(size_t) i] = 1; todo.push_back (plan.nodes[(size_t) i].parent); for (auto& s : plan.sends) if (s.from == i) todo.push_back (s.to); }

    // --- deux graphes : `session` (gros bloc) et `path` (petit bloc). Un nœud live a dans la session un double sans
    //     plugins ni fenêtre, qui additionne ses sources lues et les dépose dans un anneau.
    Part ses, path; std::vector<int> inS (plan.nodes.size(), -1), inL (plan.nodes.size(), -1); std::vector<void*> rings; std::vector<int> feedNode, ringNode;
    auto put = [&] (Part& p, OPNode n, int origin) { p.nodes.push_back (n); p.from.push_back (origin); return (int) p.nodes.size() - 1; };
    for (size_t i = 0; i < plan.nodes.size(); ++i) {
        if (! live[i]) { inS[i] = put (ses, plan.nodes[i], (int) i); continue; }
        inL[i] = put (path, plan.nodes[i], (int) i);
        OPNode d {}; d.kind = (int) i == master ? OP_MASTER : OP_GROUP; d.parent = -1; d.start = -1e5; d.duration = 2e5; d.speed = 1; inS[i] = put (ses, d, -1);
    }
    for (size_t i = 0; i < plan.nodes.size(); ++i) {
        const int par = plan.nodes[i].parent;
        if (! live[i]) { if (par >= 0) ses.nodes[(size_t) inS[i]].parent = inS[(size_t) par]; continue; }
        path.nodes[(size_t) inL[i]].parent = par >= 0 ? inL[(size_t) par] : -1;
        OPNode f {}; f.kind = OP_FEED; f.parent = inL[i]; f.speed = 1;
        feedNode.push_back (put (path, f, -1)); ringNode.push_back (inS[i]); rings.push_back (op_ring_create (bs * 8));
    }
    OPNode in {}; in.kind = OP_INPUT; in.parent = inL[(size_t) group]; in.speed = 1; put (path, in, -1);
    for (auto s : plan.sends) if (live[(size_t) s.from]) path.sends.push_back ({ inL[(size_t) s.from], inL[(size_t) s.to], s.tap, s.level_db }); else ses.sends.push_back ({ inS[(size_t) s.from], inS[(size_t) s.to], s.tap, s.level_db });

    std::unique_ptr<juce::AudioIODeviceType> type; std::unique_ptr<juce::AudioIODevice> dev;
    if (real) {
        type.reset (juce::AudioIODeviceType::createAudioIODeviceType_CoreAudio()); type->scanForDevices();
        dev.reset (type->createDevice (type->getDeviceNames (false)[type->getDefaultDeviceIndex (false)], {})); juce::BigInteger outs; outs.setRange (0, 2, true);
        if (! dev || dev->open ({}, outs, sr, bl).isNotEmpty() || dev->getCurrentBufferSizeSamples() != bl) { fprintf (stderr, "la carte refuse ce bloc\n"); return 4; }
    }

    juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm);
    std::vector<OPSource> src;
    for (auto& s : plan.sounds) src.push_back ({ { s->data.getNumChannels() > 0 ? s->data.getReadPointer (0) : nullptr, s->data.getNumChannels() > 1 ? s->data.getReadPointer (1) : nullptr }, s->data.getNumSamples(), s->sr });
    int liveLatency = 0;
    auto build = [&] (Part& p, int block, int workers) {
        p.fx.resize (p.nodes.size()); p.ctx.periodMs = 1000.0 * block / sr; p.ctx.rt = ! offline;
        for (size_t i = 0; i < p.nodes.size(); ++i) {
            if (p.from[i] >= 0) for (auto& f : plan.fx[(size_t) p.from[i]]) {
                OPFx o {}; o.host = -1;
                if (f.comp) { o.kind = OP_FX_COMPRESSOR; memcpy (o.p, f.p, sizeof f.p); p.fx[i].push_back (o); continue; }
                for (int k : f.plugins) { juce::String err; auto q = makePlugin (fm, plan.plugins[(size_t) k], sr, block, err); if (! q) { fprintf (stderr, "%s\n", err.toRawUTF8()); return false; }
                    o.id = (int) p.ctx.plugins.size(); o.latency = q->getLatencySamples(); if (&p == &path) liveLatency += p.from[i] == group || p.nodes[i].kind >= OP_STEM ? o.latency : 0; p.fx[i].push_back (o); p.ctx.plugins.push_back (std::move (q)); }
            }
            p.nodes[i].fx = p.fx[i].data(); p.nodes[i].num_fx = (int) p.fx[i].size();
        }
        OPConfig c {}; c.sr = sr; c.block = block; c.workers = workers; c.spin = 1000; c.offline = offline; c.nodes = p.nodes.data(); c.num_nodes = (int) p.nodes.size(); c.sends = p.sends.data(); c.num_sends = (int) p.sends.size();
        c.sources = src.data(); c.num_sources = (int) src.size(); c.sinc = op_sinc_table (offline, &c.sinc_len, &c.sinc_inc); c.ctx = &p.ctx; c.process = processCb; c.thread_start = threadStart; c.thread_stop = threadStop;
        p.eng = op_create (&c); return true;
    };
    // Le trajet en direct n'a AUCUN fil à lui : il ne partage rien avec la session, sauf les anneaux.
    if (counting) malloc_logger = onMalloc;
    if (! build (ses, bs, (int) opt ("workers", 6)) || ! build (path, bl, 0)) return 3;
    for (size_t k = 0; k < rings.size(); ++k) { op_set_ring (ses.eng, ringNode[k], rings[k]); op_set_ring (path.eng, feedNode[k], rings[k]); }

    const long from = std::lround (opt ("from", 0) * sr / bs) * bs, lead = (long) op_preroll (path.eng) * bl, first = from - (lead + bs - 1) / bs * bs;
    const long ahead = (long) opt ("ahead", 2) * bs; std::vector<float> sl ((size_t) bs), srr ((size_t) bs);
    std::atomic<long> written { first - (long) op_preroll (ses.eng) * bs }; std::atomic<uint32_t> tick { 0 }; std::atomic<long> now { first }; std::atomic<bool> quit { false };
    const double stall = opt ("stall-ms", 0); long stalls = 0;
    auto serve = [&] { while (written.load() < now.load() + lead + bl + ahead && ! quit.load()) {
        const long p = written.load(); op_process (ses.eng, p, sl.data(), srr.data(), 0); written.store (p + bs);
        if (stall > 0 && p > from && (p / bs) % 100 == 0) { usleep ((useconds_t) (stall * 1000)); ++stalls; } } };

    const size_t total = (size_t) (seconds * sr) / (size_t) bl * (size_t) bl; const double amp = opt ("impulse", 0); const long hit = (long) (opt ("impulse-at", 1.0) * sr) + 5;
    std::vector<float> L (total), R (total), il ((size_t) bl), ir ((size_t) bl), ol ((size_t) bl), orr ((size_t) bl);
    long at = first; auto block = [&] {
        std::fill (il.begin(), il.end(), 0.0f); const long h = from + hit - at; if (amp > 0 && h >= 0 && h < bl) il[(size_t) h] = (float) amp;
        ir = il; op_set_input (path.eng, il.data(), ir.data()); op_process (path.eng, at, ol.data(), orr.data(), 0);
        const long o = at - from; if (o >= 0 && (size_t) o + (size_t) bl <= total) { std::copy (ol.begin(), ol.end(), L.begin() + o); std::copy (orr.begin(), orr.end(), R.begin() + o); }
        at += bl; now.store (at); };
    auto head = [&] { printf ("{\"mode\":\"split\",\"live_block\":%d,\"session_block\":%d,\"live_nodes\":%zu,\"session_nodes\":%zu,\"plugins_live\":%zu,\"plugins_session\":%zu,\"live_plugin_latency\":%d", bl, bs, path.nodes.size(), ses.nodes.size(), path.ctx.plugins.size(), ses.ctx.plugins.size(), liveLatency); };
    auto misses = [&] { long m = 0; for (auto r : rings) m += op_ring_missed (r); return m; };
    auto finish = [&] { op_destroy (path.eng); op_destroy (ses.eng); malloc_logger = nullptr; for (auto r : rings) op_ring_destroy (r); };

    if (offline) {
        threadStart (&path.ctx, -1);
        while (at < from + (long) total) { serve(); block(); }
        head(); printf (",\"feed_missed\":%ld}\n", misses()); threadStop (&path.ctx, -1); finish(); return writeWav (pos[2], L, R, sr) ? 0 : 7;
    }

    { ses.ctx.rt = false; threadStart (&ses.ctx, -1); serve(); threadStop (&ses.ctx, -1); ses.ctx.rt = true; }
    std::thread driver ([&] { threadStart (&ses.ctx, -1);
        while (! quit.load()) { const uint32_t t = tick.load(); serve(); if (written.load() >= now.load() + lead + bl + ahead) waitChangeShared (tick, t, 0, kWait); }
        threadStop (&ses.ctx, -1); });
    std::vector<double> pct; pct.reserve (total / (size_t) bl + 8); const long warm = from + (long) (sr / 2); std::atomic<bool> done { false }; double c0 = 0, w0 = 0, c1 = 0, w1 = 0; uint64_t last = 0; const uint64_t per = msToTicks (period); long late = 0, x0 = 0, x1 = 0, m0 = 0, m1 = 0;
    auto step = [&] {
        if (done.load()) return;
        const uint64_t t0 = mach_absolute_time(); const bool on = at >= warm;
        if (on && w0 == 0) { w0 = ticksToMs (t0); c0 = cpuOf (getpid()); m0 = misses(); if (dev) x0 = dev->getXRunCount(); gCounting.store (counting); }
        if (on && last && t0 - last > per * 3 / 2) ++late; last = t0;
        const uint64_t t1 = mach_absolute_time(); block();
        if (at / bs != (at - bl) / bs) { tick.fetch_add (1); wakeShared (tick, kWait); }
        if (on) pct.push_back (100.0 * (double) (mach_absolute_time() - t1) / (double) per);
        if (at >= from + (long) total) { gCounting.store (false); w1 = ticksToMs (mach_absolute_time()); c1 = cpuOf (getpid()); m1 = misses(); if (dev) x1 = dev->getXRunCount(); done.store (true); }
    };
    DeviceCb cb; bool started = false; std::thread rt; const double begin = ticksToMs (mach_absolute_time());
    if (real) { cb.fn = [&] (int n, os_workgroup_t) { if (! started) { started = true; flushDenormals(); tlMidi = new juce::MidiBuffer(); setRole (1); } if (n == bl) step(); }; dev->start (&cb); }
    else rt = std::thread ([&] { threadStart (&path.ctx, -1); uint64_t next = mach_absolute_time() + per; while (! done.load()) { mach_wait_until (next); step(); next += per; if (mach_absolute_time() > next) next = mach_absolute_time(); } threadStop (&path.ctx, -1); });
    while (! done.load() && ticksToMs (mach_absolute_time()) - begin < (seconds + 15) * 1000) usleep (5000);
    if (rt.joinable()) rt.join(); if (dev) { dev->stop(); dev->close(); }
    quit.store (true); tick++; wakeShared (tick, kWait); driver.join(); if (pct.empty()) return 8;
    // Le retard de l'impulsion, relevé dans ce que la carte a reçu (n'a de sens que si la session se tait autour).
    long peak = 0; float best = 0; for (long i = std::max (0L, hit - 64); i < std::min ((long) total, hit + 2048); ++i) if (std::abs (L[(size_t) i]) > best) { best = std::abs (L[(size_t) i]); peak = i; }
    std::sort (pct.begin(), pct.end()); auto q = [&] (double f) { return pct[(size_t) std::min ((double) pct.size() - 1, f * (double) pct.size())]; }; long over = 0; for (double p : pct) over += p > 100;
    double e = 0; for (float x : L) e += x * x;
    head(); printf (",\"device\":\"%s\",\"budget_ms\":%.3f,\"blocks\":%zu,\"p50\":%.1f,\"p99\":%.1f,\"p999\":%.1f,\"max\":%.1f,\"over_budget\":%ld,\"late_callbacks\":%ld,\"xruns\":%ld,\"feed_missed\":%ld,\"stalls\":%ld,\"cores\":%.3f,\"rms\":%.5f", real ? dev->getName().toRawUTF8() : "paced", period, pct.size(), q (.5), q (.99), q (.999), pct.back(), over, late, x1 - x0, m1 - m0, stalls, (c1 - c0) / ((w1 - w0) / 1000), std::sqrt (e / (double) total));
    if (amp > 0) printf (",\"impulse_delay\":%ld", peak - hit);
    if (counting) printf (",\"alloc_engine\":%ld,\"alloc_plugin\":%ld", gAllocEngine.load(), gAllocPlugin.load());
    printf ("}\n"); finish(); return 0;
}
