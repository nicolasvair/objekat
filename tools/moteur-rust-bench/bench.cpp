// Banc de latence Rust + C++. Un fil temps réel joue le rôle du callback audio ; il appelle un moteur
// (C++ ou Rust) par engine.h, et mesure la durée de chaque bloc rapportée à son budget.
//   --variant=cpp     A : graphe C++, plugins dans le processus
//             rust    B : graphe Rust, plugins dans le processus
//             chain   C1 : graphe Rust, un aller-retour vers un hôte PAR CHAÎNE d'objet
//             batch   C2 : graphe Rust, un aller-retour PAR HÔTE (toutes ses chaînes d'un coup)
//             hybrid  D : `--live` objets dans le processus, les autres sandboxés un bloc en avance
//   --objects --chain --plugin=au:aufx:dely:appl --block --sr --seconds --workers --hosts --live
//   --spin --wait=0|1 --workgroup=0|1 --count-allocs --impulse --kill-after=S --ffi
// Une ligne JSON sur stdout. `hash` : empreinte de tous les échantillons de sortie.
#include "engine.h"
#include "plugins.h"
#include <fcntl.h>
#include <libproc.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <algorithm>
#include <cmath>
#include <thread>
using namespace mrb;
extern char** environ;

// Crochet de libmalloc : appelé à chaque malloc/realloc/free du processus, Rust compris.
extern "C" { extern void (*malloc_logger) (uint32_t type, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t); }
// Le rôle du fil passe par pthread et non par thread_local : la première lecture d'un thread_local
// fait elle-même un malloc, donc rappellerait le crochet sans fin.
static pthread_key_t gRole;                       // 0 = autre fil, 1 = moteur, 2 = dans un plugin
static void setRole (intptr_t r) { pthread_setspecific (gRole, (void*) r); }
static std::atomic<long> gAllocEngine { 0 }, gAllocPlugin { 0 };
static std::atomic<bool> gCounting { false };
static void onMalloc (uint32_t, uintptr_t, uintptr_t, uintptr_t, uintptr_t, uint32_t) {
    if (! gCounting.load (std::memory_order_relaxed)) return;
    const auto role = (intptr_t) pthread_getspecific (gRole);
    if (role == 2) gAllocPlugin.fetch_add (1, std::memory_order_relaxed);
    else if (role == 1) gAllocEngine.fetch_add (1, std::memory_order_relaxed);
}

struct Usage { double cpu = 0; };
static double cpuOf (pid_t pid) {
    rusage_info_v4 ri {};
    if (proc_pid_rusage (pid, RUSAGE_INFO_V4, (rusage_info_t*) &ri) != 0) return 0;
    return ticksToMs (ri.ri_user_time + ri.ri_system_time) / 1000.0;
}

struct Ctx {
    std::vector<Chain> chains;
    double periodMs = 0;
    os_workgroup_t wg = nullptr;
    std::atomic<int> joinFailures { 0 };
};
static thread_local juce::MidiBuffer* tlMidi = nullptr;
static thread_local os_workgroup_join_token_s tlToken;
static thread_local bool tlJoined = false;

static void threadStart (void* c, int32_t) {
    auto& x = *(Ctx*) c;
    makeRealtime (x.periodMs); flushDenormals();
    if (x.wg) { tlJoined = os_workgroup_join (x.wg, &tlToken) == 0; if (! tlJoined) x.joinFailures.fetch_add (1); }
    tlMidi = new juce::MidiBuffer();
    setRole (1);
}
static void threadStop (void* c, int32_t) {
    setRole (0);
    delete tlMidi; tlMidi = nullptr;
    if (tlJoined) os_workgroup_leave (((Ctx*) c)->wg, &tlToken);
}
static void processCb (void* c, int32_t obj, float* const* ch, int32_t n) {
    setRole (2);
    processChain (((Ctx*) c)->chains[(size_t) obj], *tlMidi, ch, n);
    setRole (1);
}
__attribute__ ((noinline)) static void emptyCb (void*, int32_t, float* const*, int32_t) { asm volatile (""); }

struct HostProc { std::string name; Region* r = nullptr; int slots = 0; pid_t pid = -1; std::vector<OESlot> oe; bool reaped = false; };

int main (int argc, char** argv) {
    pthread_key_create (&gRole, nullptr);
    std::string variant = "rust", plugin = "au:aufx:dely:appl";
    int objects = 50, chain = 4, block = 64, workers = 7, hosts = 4, live = 4, spin = 2000, wait = 0, useWg = 1, hostThreads = 2;
    double sr = 48000, seconds = 6, killAfter = -1; bool countAllocs = false, impulse = false, ffi = false;
    for (int i = 1; i < argc; ++i) {
        const char* v; const char* s = argv[i];
        if ((v = argVal (s, "--variant="))) variant = v;
        else if ((v = argVal (s, "--plugin="))) plugin = v;
        else if ((v = argVal (s, "--objects="))) objects = atoi (v);
        else if ((v = argVal (s, "--chain="))) chain = atoi (v);
        else if ((v = argVal (s, "--block="))) block = atoi (v);
        else if ((v = argVal (s, "--workers="))) workers = atoi (v);
        else if ((v = argVal (s, "--hosts="))) hosts = atoi (v);
        else if ((v = argVal (s, "--host-threads="))) hostThreads = atoi (v);
        else if ((v = argVal (s, "--live="))) live = atoi (v);
        else if ((v = argVal (s, "--spin="))) spin = atoi (v);
        else if ((v = argVal (s, "--wait="))) wait = atoi (v);
        else if ((v = argVal (s, "--workgroup="))) useWg = atoi (v);
        else if ((v = argVal (s, "--sr="))) sr = atof (v);
        else if ((v = argVal (s, "--seconds="))) seconds = atof (v);
        else if ((v = argVal (s, "--kill-after="))) killAfter = atof (v);
        else if (! strcmp (s, "--count-allocs")) countAllocs = true;
        else if (! strcmp (s, "--impulse")) impulse = true;
        else if (! strcmp (s, "--ffi")) ffi = true;
        else { fprintf (stderr, "unknown argument: %s\n", s); return 2; }
    }
    if (ffi) {
        double a = 1e9, b = 1e9;
        for (int k = 0; k < 20; ++k) { a = std::min (a, oecpp_ffi_ns (emptyCb, nullptr, 2'000'000)); b = std::min (b, oers_ffi_ns (emptyCb, nullptr, 2'000'000)); }
        printf ("{\"ffi_cpp_to_cpp_ns\":%.2f,\"ffi_rust_to_cpp_ns\":%.2f}\n", a, b);
        return 0;
    }
    if (block > kMaxBlock || objects < 1) return 2;
    const int mode = variant == "chain" ? OE_CHAIN : variant == "batch" ? OE_BATCH : variant == "hybrid" ? OE_HYBRID : OE_INPROC;
    if (mode == OE_INPROC && variant != "cpp" && variant != "rust") { fprintf (stderr, "unknown variant\n"); return 2; }
    if (mode == OE_HYBRID && objects <= live) { fprintf (stderr, "hybrid needs objects > live\n"); return 2; }
    const bool cpp = variant == "cpp";
    const double periodMs = 1000.0 * block / sr;
    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();

    Ctx ctx; ctx.periodMs = periodMs;
    os_workgroup_interval_t wgi = nullptr; mach_port_t wgPort = MACH_PORT_NULL;
    if (useWg) {
        wgi = AudioWorkIntervalCreate ("mrb", OS_CLOCK_MACH_ABSOLUTE_TIME, nullptr);
        if (! wgi || os_workgroup_copy_port (wgi, &wgPort) != 0) { fprintf (stderr, "no audio workgroup\n"); return 4; }
        ctx.wg = wgi;
    }

    // --- plugins -------------------------------------------------------------------------------
    const int inside = mode == OE_INPROC ? objects : mode == OE_HYBRID ? live : 0, outside = objects - inside;
    const double load0 = ticksToMs (mach_absolute_time());
    std::vector<HostProc> hp;
    if (outside > 0) {
        hosts = std::min (hosts, outside);
        hp.resize ((size_t) hosts);
        std::string path = argv[0]; path = path.substr (0, path.find_last_of ('/') + 1) + "mrb-plughost";
        for (int g = 0; g < hosts; ++g) {
            auto& h = hp[(size_t) g];
            h.slots = outside / hosts + (g < outside % hosts ? 1 : 0);
            h.name = "/mrb." + std::to_string (getpid()) + "." + std::to_string (g);
            const int fd = shm_open (h.name.c_str(), O_RDWR | O_CREAT | O_EXCL, 0600);
            if (fd < 0 || ftruncate (fd, (off_t) regionBytes (h.slots)) != 0) { perror ("shm"); return 4; }
            void* m = mmap (nullptr, regionBytes (h.slots), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
            close (fd);
            if (m == MAP_FAILED) return 4;
            h.r = new (m) Region(); h.r->numSlots = h.slots;
            for (int s = 0; s < h.slots; ++s) {
                auto& x = h.r->slots[s];
                h.oe.push_back ({ (uint32_t*) &x.sreq, (uint32_t*) &x.sdone, { x.in[0], x.in[1] }, { x.out[0], x.out[1] } });
            }
            std::vector<std::string> a = { path, "--shm=" + h.name, "--slots=" + std::to_string (h.slots), "--chain=" + std::to_string (chain),
                "--plugin=" + plugin, "--sr=" + std::to_string ((int) sr), "--block=" + std::to_string (block), "--threads=" + std::to_string (hostThreads),
                "--per-slot=" + std::to_string (mode == OE_CHAIN), "--spin=" + std::to_string (spin), "--wait=" + std::to_string (wait) };
            std::vector<char*> av; for (auto& s : a) av.push_back (s.data()); av.push_back (nullptr);
            posix_spawnattr_t at; posix_spawnattr_init (&at);
            if (wgPort != MACH_PORT_NULL) mach_ports_register (mach_task_self(), &wgPort, 1);   // hérité par l'enfant
            if (posix_spawn (&h.pid, path.c_str(), nullptr, &at, av.data(), environ) != 0) { perror ("spawn"); return 5; }
            posix_spawnattr_destroy (&at);
        }
    }
    juce::AudioPluginFormatManager fm;
    juce::addHeadlessDefaultFormatsToManager (fm);
    ctx.chains.resize ((size_t) inside);
    for (auto& c : ctx.chains) { juce::String err; if (! loadChain (fm, plugin, chain, sr, block, c, err)) { fprintf (stderr, "load: %s\n", err.toRawUTF8()); return 3; } }
    bool failed = false;
    for (auto& h : hp)
        for (;;) {
            const int r = h.r->ready.load(); int st;
            if (r == 1) break;
            if (r < 0 || waitpid (h.pid, &st, WNOHANG) == h.pid) { fprintf (stderr, "host failed: %s\n", h.r->error); failed = true; break; }
            usleep (1000);
        }
    if (failed) { for (auto& h : hp) { h.r->quit.store (1); shm_unlink (h.name.c_str()); } return 6; }
    const double loadMs = ticksToMs (mach_absolute_time()) - load0;

    // --- moteur --------------------------------------------------------------------------------
    std::vector<float> source (480000);
    { uint32_t x = 12345; for (auto& s : source) { x = x * 1664525u + 1013904223u; s = ((float) (x >> 8) / 8388608.0f - 1.0f) * 0.1f; } }
    std::vector<OEHost> oh;
    for (auto& h : hp) oh.push_back ({ (uint32_t*) &h.r->req, (uint32_t*) &h.r->done, (uint64_t*) &h.r->ticket, (int32_t*) &h.r->remaining, (int32_t*) &h.r->dead, h.slots, h.oe.data() });
    OEConfig cfg { objects, 8, block, workers, spin, mode, live, wait, source.data(), (int64_t) source.size(), (int32_t) oh.size(), oh.data(),
                   &ctx, processCb, threadStart, threadStop };
    if (countAllocs) malloc_logger = onMalloc;
    void* eng = cpp ? oecpp_create (&cfg) : oers_create (&cfg);

    const long total = (long) (seconds * sr / block), warm = (long) (0.5 * sr / block);
    std::vector<double> pct; pct.reserve ((size_t) total);
    long missedBlocks = 0, overBudget = 0, mutedBlocks = 0, badAfterDeath = 0, blocksAfterDeath = 0, mutedWarm = 0; long impulseOut = -1;
    uint64_t hash = 1469598103934665603ull; double energy = 0;
    double cpu0 = 0, cpu1 = 0, wall0 = 0, wall1 = 0; std::vector<double> hc0 (hp.size()), hc1 (hp.size());
    std::atomic<bool> finished { false };
    long selfTest = -1;

    std::thread rt ([&] {
        threadStart (&ctx, -1);
        if (countAllocs) {                              // le compteur voit-il une allocation ? (5 attendues)
            gCounting.store (true);
            void* volatile p[5]; for (auto& q : p) q = malloc (100);
            selfTest = gAllocEngine.exchange (0);
            gCounting.store (false);
            for (auto& q : p) free (q);
        }
        std::vector<float> in ((size_t) block), l ((size_t) block), r ((size_t) block);
        const uint64_t period = msToTicks (periodMs);
        uint32_t x = 777;
        uint64_t next = mach_absolute_time() + period;
        for (long b = 0; b < total; ++b) {
            if (b == warm) {
                wall0 = ticksToMs (mach_absolute_time()); cpu0 = cpuOf (getpid());
                for (size_t g = 0; g < hp.size(); ++g) hc0[g] = cpuOf (hp[g].pid);
                gCounting.store (countAllocs);
            }
            for (auto& s : in) { x = x * 1664525u + 1013904223u; s = impulse ? 0.f : ((float) (x >> 8) / 8388608.0f - 1.0f) * 0.1f; }
            if (impulse && b == warm + 10) in[17] = 1.0f;
            mach_wait_until (next);
            const uint64_t t0 = mach_absolute_time();
            // L'hôte doit répondre avant 80 % du bloc. Pendant la chauffe on l'attend : un bloc sauté
            // changerait l'état des réverbs, donc l'empreinte de toute la suite.
            const uint64_t deadline = b < warm ? t0 + msToTicks (500) : t0 + period * 8 / 10;
            if (wgi) os_workgroup_interval_start (wgi, t0, t0 + period, nullptr);
            const int muted = cpp ? oecpp_process (eng, b * block, in.data(), l.data(), r.data(), deadline)
                                  : oers_process (eng, b * block, in.data(), l.data(), r.data(), deadline);
            const uint64_t t1 = mach_absolute_time();
            if (wgi) os_workgroup_interval_finish (wgi, nullptr);
            if (b < warm && muted) ++mutedWarm;
            if (b >= warm) {
                const double p = 100.0 * (double) (t1 - t0) / (double) period;
                pct.push_back (p);
                if (p > 100) ++overBudget;
                if (muted) ++mutedBlocks;
                if (p > 100 || muted) ++missedBlocks;
                if (! hp.empty() && hp[0].r->dead.load()) { ++blocksAfterDeath; if (muted != hp[0].slots || p > 100) ++badAfterDeath; }
                for (int i = 0; i < block; ++i)
                    for (float v : { l[(size_t) i], r[(size_t) i] }) { uint32_t u; memcpy (&u, &v, 4); hash = (hash ^ u) * 1099511628211ull; energy += (double) v * v; }
                if (impulse && b == warm + 10) for (int i = 0; i < block; ++i) if (std::abs (l[(size_t) i]) > 0.01f && impulseOut < 0) impulseOut = i - 17;
            }
            next += period;
            if (mach_absolute_time() > next) next = mach_absolute_time();
        }
        gCounting.store (false);
        wall1 = ticksToMs (mach_absolute_time()); cpu1 = cpuOf (getpid());
        for (size_t g = 0; g < hp.size(); ++g) hc1[g] = cpuOf (hp[g].pid);
        threadStop (&ctx, -1);
        finished.store (true);
    });
    const double start = ticksToMs (mach_absolute_time()); bool killed = false;
    while (! finished.load()) {
        CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.002, true);
        if (killAfter >= 0 && ! killed && ! hp.empty() && ticksToMs (mach_absolute_time()) - start > killAfter * 1000) { kill (hp[0].pid, SIGKILL); killed = true; }
        for (auto& h : hp) { int st; if (! h.reaped && waitpid (h.pid, &st, WNOHANG) == h.pid) { h.reaped = true; h.r->dead.store (1); } }
    }
    rt.join();
    if (cpp) oecpp_destroy (eng); else oers_destroy (eng);
    malloc_logger = nullptr;

    std::sort (pct.begin(), pct.end());
    auto q = [&] (double f) { return pct[(size_t) std::min ((double) pct.size() - 1, f * (double) pct.size())]; };
    double hostCpu = 0; for (size_t g = 0; g < hp.size(); ++g) if (! hp[g].reaped) hostCpu += hc1[g] - hc0[g];
    const double wall = (wall1 - wall0) / 1000.0;
    printf ("{\"variant\":\"%s\",\"plugin\":\"%s\",\"objects\":%d,\"chain\":%d,\"block\":%d,\"hosts\":%zu,\"live\":%d,\"workers\":%d,\"spin\":%d,\"wait\":%d,\"workgroup\":%d,"
            "\"budget_ms\":%.3f,\"load_ms\":%.0f,\"blocks\":%zu,\"p50\":%.2f,\"p99\":%.2f,\"p999\":%.2f,\"max\":%.1f,\"missed\":%ld,\"over_budget\":%ld,\"muted\":%ld,"
            "\"cores_app\":%.3f,\"cores_hosts\":%.3f,\"rms\":%.6f,\"hash\":\"%016llx\",\"join_failures\":%d,\"muted_warmup\":%ld",
            variant.c_str(), plugin.c_str(), objects, chain, block, hp.size(), mode == OE_HYBRID ? live : inside, workers, spin, wait, useWg,
            periodMs, loadMs, pct.size(), q (0.5), q (0.99), q (0.999), pct.back(), missedBlocks, overBudget, mutedBlocks,
            (cpu1 - cpu0) / wall, hostCpu / wall, std::sqrt (energy / (2.0 * block * (double) pct.size())), (unsigned long long) hash, ctx.joinFailures.load(), mutedWarm);
    if (countAllocs) printf (",\"alloc_selftest\":%ld,\"alloc_engine\":%ld,\"alloc_plugin\":%ld", selfTest, gAllocEngine.load(), gAllocPlugin.load());
    if (impulse) printf (",\"added_latency_samples\":%ld", impulseOut);
    if (killed) printf (",\"blocks_after_death\":%ld,\"other_hosts_bad_blocks\":%ld", blocksAfterDeath, badAfterDeath);
    printf ("}\n");
    ctx.chains.clear();
    for (auto& h : hp) { h.r->quit.store (1); shm_unlink (h.name.c_str()); }
    for (auto& h : hp) if (! h.reaped) { int st; waitpid (h.pid, &st, 0); }
    return 0;
}
