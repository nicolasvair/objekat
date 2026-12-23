// Banc de latence — l'hôte de plugins : un processus, `slots` chaînes, sur une région partagée.
//   mrb-plughost --shm= --slots= --chain= --plugin= --sr= --block= --threads= --per-slot=0|1 --spin= --wait=0|1
// per-slot=1 : un fil par slot, chaque chaîne a sa requête (mode « chain »).
// per-slot=0 : `threads` fils se partagent tous les slots d'une requête unique (modes batch / hybrid).
#include "plugins.h"
#include <fcntl.h>
#include <sys/mman.h>
#include <thread>
using namespace mrb;

int main (int argc, char** argv) {
    std::string shm, plugin; int slots = 1, chain = 1, block = 64, threads = 1, perSlot = 0, spin = 2000, wait = 0; double sr = 48000;
    for (int i = 1; i < argc; ++i) {
        if (auto v = argVal (argv[i], "--shm=")) shm = v;
        else if (auto v = argVal (argv[i], "--plugin=")) plugin = v;
        else if (auto v = argVal (argv[i], "--slots=")) slots = atoi (v);
        else if (auto v = argVal (argv[i], "--chain=")) chain = atoi (v);
        else if (auto v = argVal (argv[i], "--block=")) block = atoi (v);
        else if (auto v = argVal (argv[i], "--threads=")) threads = atoi (v);
        else if (auto v = argVal (argv[i], "--per-slot=")) perSlot = atoi (v);
        else if (auto v = argVal (argv[i], "--spin=")) spin = atoi (v);
        else if (auto v = argVal (argv[i], "--wait=")) wait = atoi (v);
        else if (auto v = argVal (argv[i], "--sr=")) sr = atof (v);
    }
    const int fd = shm_open (shm.c_str(), O_RDWR, 0600);
    if (fd < 0) { perror ("plughost shm_open"); return 2; }
    auto* r = (Region*) mmap (nullptr, regionBytes (slots), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    close (fd);
    if (r == MAP_FAILED) return 2;

    // Le groupe de travail audio du banc, reçu par port mach (mach_ports_register, hérité).
    os_workgroup_t wg = nullptr;
    {
        mach_port_array_t ports = nullptr; mach_msg_type_number_t n = 0;
        if (mach_ports_lookup (mach_task_self(), &ports, &n) == KERN_SUCCESS && n > 0 && MACH_PORT_VALID (ports[0]))
            wg = os_workgroup_create_with_port ("mrb", ports[0]);
    }

    juce::MessageManager::getInstance()->setCurrentThreadAsMessageThread();
    juce::AudioPluginFormatManager fm;
    juce::addHeadlessDefaultFormatsToManager (fm);
    std::vector<Chain> chains ((size_t) slots);
    for (auto& c : chains) {
        juce::String err;
        if (! loadChain (fm, plugin, chain, sr, block, c, err)) {
            snprintf (r->error, sizeof (r->error), "%s", err.toRawUTF8());
            r->ready.store (-1); return 3;
        }
    }

    const double periodMs = 1000.0 * block / sr;
    std::atomic<int> joinFailures { 0 };
    auto runSlot = [&] (int i, juce::MidiBuffer& midi) {
        Slot& s = r->slots[i];
        for (int k = 0; k < 2; ++k) memcpy (s.out[k], s.in[k], sizeof (float) * (size_t) block);
        float* ch[2] = { s.out[0], s.out[1] };
        processChain (chains[(size_t) i], midi, ch, block);
    };
    std::vector<std::thread> pool;
    for (int t = 0; t < (perSlot ? slots : threads); ++t)
        pool.emplace_back ([&, t] {
            makeRealtime (periodMs); flushDenormals();
            os_workgroup_join_token_s token; bool joined = false;
            if (wg) { joined = os_workgroup_join (wg, &token) == 0; if (! joined) joinFailures.fetch_add (1); }
            juce::MidiBuffer midi;
            auto& reqVar = perSlot ? r->slots[t].sreq : r->req;
            uint32_t seen = 0;
            while (! r->quit.load (std::memory_order_relaxed)) {
                const uint32_t e = reqVar.load (std::memory_order_acquire);
                if (e == seen) { waitChangeShared (reqVar, seen, spin, wait); continue; }
                seen = e;
                if (perSlot) {
                    runSlot (t, midi);
                    r->slots[t].sdone.store (e, std::memory_order_release);
                    wakeShared (r->slots[t].sdone, wait);
                    continue;
                }
                for (;;) {
                    const uint64_t tk = r->ticket.fetch_add (1, std::memory_order_acq_rel);
                    const int i = (int) (tk & 0xffffffffu);
                    if (i >= slots) break;
                    runSlot (i, midi);
                    if (r->remaining.fetch_sub (1, std::memory_order_acq_rel) == 1) {
                        r->done.store ((uint32_t) (tk >> 32), std::memory_order_release);
                        wakeShared (r->done, wait);
                    }
                }
            }
            if (joined) os_workgroup_leave (wg, &token);
        });
    r->ticket.store (1ull << 30);
    r->ready.store (1, std::memory_order_release);
    while (! r->quit.load (std::memory_order_relaxed)) {
        CFRunLoopRunInMode (kCFRunLoopDefaultMode, 0.05, true);
        if (getppid() == 1) _exit (0);                 // le banc est mort : ne pas rester orphelin
    }
    for (auto& t : pool) t.join();
    if (joinFailures.load()) fprintf (stderr, "plughost: %d workgroup joins failed\n", joinFailures.load());
    chains.clear();
    return 0;
}
