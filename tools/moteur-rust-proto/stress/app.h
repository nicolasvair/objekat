// `op-proto app PROJET [PROJET…] [--seed=0] [--seconds=3] [--block=256] [--out=DOSSIER]` : le `Player` de l'app (player.h) conduit par les mêmes fils
// qu'elle, en désordre : le principal (transport, documents, écoutes, prises, relevés), celui qui lit les documents, la carte (simulée), le clavier.
// Fait pour les détecteurs (../sanitize.sh). Inclus par host.cpp, hors de l'app.
#pragma once
#include "../player.h"
static int appBench (std::map<std::string, std::string>& a, const std::vector<std::string>& pos) {
    auto opt = [&] (const char* k, double d) { return a.count (k) ? atof (a[k].c_str()) : d; };
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread(); juce::AudioPluginFormatManager fm; juce::addHeadlessDefaultFormatsToManager (fm);
    const double sr = 48000; juce::Random r ((juce::int64) opt ("seed", 0)); std::vector<juce::File> files; for (size_t i = 1; i < pos.size(); ++i) files.push_back (juce::File::getCurrentWorkingDirectory().getChildFile (pos[i]));
    if (files.empty()) return 2;
    const juce::File out (a.count ("out") ? juce::String (a["out"]) : juce::File::getSpecialLocation (juce::File::tempDirectory).getFullPathName());
    std::mutex cardLock, playerLock, reading, inbox, midiLock; std::shared_ptr<Player> player; std::atomic<bool> stop { false }; std::atomic<int> wantDoc { -1 };
    std::deque<std::pair<std::shared_ptr<Player>, std::shared_ptr<Doc>>> arrived; std::shared_ptr<KeyDoor> door;
    int H = (int) opt ("block", 256); std::atomic<long> rendered { 0 }; std::atomic<bool> loud { false };
    const Setup setup { opt ("complex", 0) != 0, (int) opt ("input-latency", 0), std::max (1, (int) opt ("pairs", 1)) };
    auto make = [&] (int h) {
        auto next = std::make_shared<Player> (sr, h, fm, setup); if (player) { next->want = player->head(); if (player->playing) next->play(); else next->seek (next->want); }
        std::lock_guard<std::mutex> c (cardLock); { std::lock_guard<std::mutex> g (playerLock); std::swap (player, next); } if (next) next->halt(); return next;
    };
    make (H);
    // La carte : JUCE tient son verrou pendant le rappel, comme ici.
    std::thread card ([&] { std::vector<float> l (4096), z (4096); const float* in[Player::kIn] = { z.data(), z.data() };
        while (! stop.load()) { int h; { std::lock_guard<std::mutex> g (cardLock); h = player->H; std::vector<std::vector<float>> rr ((size_t) (2 * setup.pairs), std::vector<float> ((size_t) h)); std::vector<float*> to { l.data() }; for (size_t k = 1; k < rr.size(); ++k) to.push_back (rr[k].data()); player->callback (in, to.data(), h); for (int i = 0; i < h; ++i) if (l[(size_t) i] != 0) { loud.store (true); break; } } rendered.fetch_add (h); usleep ((useconds_t) (1e6 * h / sr)); } });
    std::thread reader ([&] { while (! stop.load()) { const int k = wantDoc.exchange (-1); if (k < 0) { usleep (500); continue; }
        std::shared_ptr<Doc> D; std::shared_ptr<Player> p; { std::lock_guard<std::mutex> g (reading); { std::lock_guard<std::mutex> h (playerLock); p = player; } D = p->read (juce::JSON::parse (files[(size_t) k]), files[(size_t) k].getParentDirectory(), {}); }
        std::lock_guard<std::mutex> g (inbox); arrived.push_back ({ std::move (p), std::move (D) }); } });
    std::thread midi ([&] { juce::Random q ((juce::int64) opt ("seed", 0) + 1); while (! stop.load()) { usleep ((useconds_t) (1000 + q.nextInt (8000)));
        std::shared_ptr<Player> p; { std::lock_guard<std::mutex> g (playerLock); p = player; } const auto n = (uint8_t) (48 + q.nextInt (24)); const int64_t c = p->x.keyAt (mach_absolute_time());
        std::lock_guard<std::mutex> g (midiLock); if (door && door->open.load()) op_midi_in_push (door->q, c, q.nextBool() ? 0x90 : 0x80, n, 90); } });
    wantDoc.store (0); bool taking = false; int gestures = 0, opened = 0, takes = 0, cards = 0; long probes = 0; double sum = 0; const auto end = juce::Time::getMillisecondCounterHiRes() + 1000 * opt ("seconds", 3);
    std::shared_ptr<Doc> shown;
    while (juce::Time::getMillisecondCounterHiRes() < end) {
        usleep ((useconds_t) (500 + r.nextInt (12000)));
        for (;;) { std::pair<std::shared_ptr<Player>, std::shared_ptr<Doc>> x; { std::lock_guard<std::mutex> g (inbox); if (arrived.empty()) break; x = std::move (arrived.front()); arrived.pop_front(); } if (x.second && x.first == player) { player->open (x.second); shown = x.second; ++opened; } }
        // à chaque tour, comme l'interface : la tête, les documents lâchés, et les relevés de `perf.audio_probe`
        sum += (double) player->head(); player->x.prune(); if (reading.try_lock()) { std::lock_guard<std::mutex> g (reading, std::adopt_lock); player->sweep(); }
        if (opt ("probe", 1) != 0) { const auto& p = player->probe; sum += (double) p.missed.load() + (double) p.preroll.load() + p.serveMs.load() + p.worstServe.load() + (double) p.edits.load(); ++probes; }
        ++gestures; const int k = r.nextInt (12); const int64_t t = r.nextInt (96000);
        if (k < 2) player->play(); else if (k == 2) player->stop(); else if (k < 5) player->seek (t); else if (k == 5) player->loop (t, t + 300 + r.nextInt (48000)); else if (k == 6) player->loop (0, 0);
        else if (k < 9) wantDoc.store (r.nextInt ((int) files.size()));
        else if (k == 9 && shown) { std::vector<Listen> w; std::shared_ptr<KeyDoor> d; for (size_t i = 0; i < shown->plan.nodes.size() && w.size() < 3; ++i) if (shown->plan.nodes[i].kind == OP_GROUP && r.nextBool()) { Listen y; y.name = shown->plan.names[i]; y.group = true; y.count = r.nextInt (3); if (y.count == 0) { if (! d) d = std::make_shared<KeyDoor>(); y.door = d; } w.push_back (y); }
            { std::lock_guard<std::mutex> g (midiLock); door = d; } player->listen (w); }
        else if (k == 10 && player->ready.load()) { if (! taking) { taking = player->arm ({ { (out.getFullPathName() + "/app-" + juce::String (takes++) + ".wav").toStdString(), 0, 2 } }); if (taking) { if (player->playing) player->post ({ Player::kPunch }); else player->play (true); } } else { player->post ({ Player::kCut }); player->closeRec(); taking = false; } }
        else if (k == 11 && ! taking && r.nextInt (4) == 0) { H = H == 256 ? 128 : 256; auto was = make (H); was.reset(); ++cards; wantDoc.store (r.nextInt ((int) files.size())); }
    }
    if (taking) { player->post ({ Player::kCut }); player->closeRec(); }
    stop.store (true); card.join(); reader.join(); midi.join(); arrived.clear(); shown.reset(); player.reset();
    printf ("{\"gestures\":%d,\"opened\":%d,\"takes\":%d,\"cards\":%d,\"rendered\":%ld,\"probes\":%ld,\"sound\":%d,\"sum\":%d}\n", gestures, opened, takes, cards, rendered.load(), probes, (int) loud.load(), (int) std::isfinite (sum)); return 0;
}
