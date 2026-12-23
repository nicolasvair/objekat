// Banc de latence — un aller-retour nu entre deux processus temps réel, à la cadence d'un bloc.
// Trois réveils : os_sync (public, macOS 14.4+), __ulock (privé), sémaphore Mach (public, toutes versions).
//   mrb-pingpong --kind=0|1|2 --spin=N --period=1.333 --count=3000
#include "common.h"
#include <mach/semaphore.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <fcntl.h>
#include <algorithm>
using namespace mrb;
extern char** environ;
struct Shm { alignas (128) std::atomic<uint32_t> req { 0 }; alignas (128) std::atomic<uint32_t> done { 0 }; std::atomic<int> ready { 0 }; };

static void waitVar (std::atomic<uint32_t>& a, uint32_t seen, int spin, int kind, semaphore_t sem) {
    for (int i = 0; i < spin; ++i) { if (a.load (std::memory_order_acquire) != seen) return; relax(); }
    while (a.load (std::memory_order_acquire) == seen) {
        if (kind == 2) { mach_timespec_t t { 0, 100'000'000 }; semaphore_timedwait (sem, t); }
        else sleepShared (a, seen, 100'000'000ull, kind);
    }
}
static void post (std::atomic<uint32_t>& a, uint32_t v, int kind, semaphore_t sem) {
    a.store (v, std::memory_order_release);
    if (kind == 2) semaphore_signal (sem); else wakeShared (a, kind);
}
int main (int argc, char** argv) {
    int kind = 0, spin = 0, count = 3000; double period = 64000.0 / 48000.0; std::string child;
    for (int i = 1; i < argc; ++i) {
        if (auto v = argVal (argv[i], "--kind=")) kind = atoi (v);
        else if (auto v = argVal (argv[i], "--spin=")) spin = atoi (v);
        else if (auto v = argVal (argv[i], "--count=")) count = atoi (v);
        else if (auto v = argVal (argv[i], "--period=")) period = atof (v);
        else if (auto v = argVal (argv[i], "--child=")) child = v;
    }
    const std::string name = child.empty() ? "/mrbpp." + std::to_string (getpid()) : child;
    const int fd = shm_open (name.c_str(), child.empty() ? O_RDWR | O_CREAT | O_EXCL : O_RDWR, 0600);
    if (fd < 0) { perror ("shm_open"); return 2; }
    if (child.empty() && ftruncate (fd, sizeof (Shm)) != 0) return 2;
    auto* m = (Shm*) mmap (nullptr, sizeof (Shm), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (m == MAP_FAILED) return 2;
    semaphore_t s[2] = {};
    if (! child.empty()) {
        mach_port_array_t p; mach_msg_type_number_t n = 0;
        if (mach_ports_lookup (mach_task_self(), &p, &n) != KERN_SUCCESS || n < 2) return 3;
        s[0] = p[0]; s[1] = p[1];
        makeRealtime (period);
        m->ready.store (1);
        for (int i = 0; i < count; ++i) { waitVar (m->req, (uint32_t) i, spin, kind, s[0]); post (m->done, (uint32_t) i + 1, kind, s[1]); }
        return 0;
    }
    new (m) Shm();
    for (auto& x : s) if (semaphore_create (mach_task_self(), &x, SYNC_POLICY_FIFO, 0) != KERN_SUCCESS) return 3;
    std::vector<std::string> a = { argv[0], "--child=" + name, "--kind=" + std::to_string (kind), "--spin=" + std::to_string (spin), "--count=" + std::to_string (count), "--period=" + std::to_string (period) };
    std::vector<char*> av; for (auto& x : a) av.push_back (x.data()); av.push_back (nullptr);
    posix_spawnattr_t at; posix_spawnattr_init (&at); mach_ports_register (mach_task_self(), s, 2);
    pid_t pid; if (posix_spawn (&pid, argv[0], nullptr, &at, av.data(), environ) != 0) { perror ("spawn"); return 5; }
    for (int i = 0; i < 5000 && ! m->ready.load(); ++i) usleep (1000);
    if (! m->ready.load()) { fprintf (stderr, "child not ready\n"); kill (pid, SIGKILL); shm_unlink (name.c_str()); return 6; }
    usleep (50000);
    makeRealtime (period);
    std::vector<double> us; us.reserve ((size_t) count);
    uint64_t next = mach_absolute_time();
    for (int i = 0; i < count; ++i) {
        next += msToTicks (period); mach_wait_until (next);
        const uint64_t t0 = mach_absolute_time();
        post (m->req, (uint32_t) i + 1, kind, s[0]);
        waitVar (m->done, (uint32_t) i, spin, kind, s[1]);
        us.push_back (ticksToMs (mach_absolute_time() - t0) * 1000.0);
    }
    int st; waitpid (pid, &st, 0); shm_unlink (name.c_str());
    std::sort (us.begin(), us.end());
    const char* names[] = { "os_sync", "ulock", "mach_semaphore" };
    printf ("{\"pingpong\":\"%s\",\"spin\":%d,\"period_ms\":%.3f,\"count\":%d,\"p50_us\":%.1f,\"p99_us\":%.1f,\"max_us\":%.1f}\n",
            names[kind], spin, period, count, us[us.size() / 2], us[us.size() * 99 / 100], us.back());
}
