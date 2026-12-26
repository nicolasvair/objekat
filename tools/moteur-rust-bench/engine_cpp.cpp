// Banc de latence — le jumeau C++ de engine-rs/ (mode « tout dans le processus » seulement).
// Même graphe, même ordonnanceur, même arithmétique : la sortie doit être identique AU BIT PRÈS.
// Compilé avec -ffp-contract=off : clang fusionnerait sinon a*b+c, ce que Rust ne fait pas.
#include "engine.h"
#include <os/os_sync_wait_on_address.h>
#include <mach/mach_time.h>
#include <algorithm>
#include <atomic>
#include <memory>
#include <thread>
#include <vector>

namespace {
constexpr int64_t kFade = 480, kWindow = 96000;
using A32 = std::atomic<uint32_t>;

inline void relax() {
   #if defined (__arm64__)
    __builtin_arm_yield();
   #else
    __builtin_ia32_pause();
   #endif
}
void waitUntil (A32& a, uint32_t target, int spin) {
    for (int i = 0; i < spin; ++i) { if (a.load (std::memory_order_acquire) == target) return; relax(); }
    for (;;) {
        const uint32_t v = a.load (std::memory_order_acquire);
        if (v == target) return;
        os_sync_wait_on_address (&a, v, 4, OS_SYNC_WAIT_ON_ADDRESS_NONE);
    }
}
void waitChange (A32& a, uint32_t v, int spin) {
    for (int i = 0; i < spin; ++i) { if (a.load (std::memory_order_acquire) != v) return; relax(); }
    os_sync_wait_on_address_with_timeout (&a, v, 4, OS_SYNC_WAIT_ON_ADDRESS_NONE, OS_CLOCK_MACH_ABSOLUTE_TIME, 100'000'000ull);
}

struct Pair { std::vector<float> ch[2]; };
template <typename T> struct alignas (64) Pad { std::atomic<T> v { 0 }; };

struct Engine {
    OEConfig c;
    std::vector<Pair> bufs, stems;
    std::unique_ptr<Pad<int32_t>[]> stemLeft;
    Pad<uint64_t> ticket;
    Pad<uint32_t> epoch, done;
    Pad<int32_t> remaining;
    int64_t pos = 0;
    const float* input = nullptr;
    std::atomic<bool> quit { false };
    std::vector<std::thread> threads;

    explicit Engine (const OEConfig& cfg) : c (cfg), bufs ((size_t) cfg.objects), stems ((size_t) cfg.stems),
                                            stemLeft (new Pad<int32_t>[(size_t) cfg.stems]) {
        for (auto* v : { &bufs, &stems }) for (auto& p : *v) for (auto& x : p.ch) x.assign ((size_t) c.block, 0.f);
        for (int w = 0; w < c.workers; ++w) threads.emplace_back ([this, w] { worker (w); });
    }
    ~Engine() {
        quit.store (true);
        ticket.v.store (1ull << 30);
        epoch.v.fetch_add (1);
        os_sync_wake_by_address_all (&epoch.v, 4, OS_SYNC_WAKE_BY_ADDRESS_NONE);
        for (auto& t : threads) t.join();
    }

    void renderSource (int32_t obj, float* l, float* r) const {
        const int n = c.block;
        if (obj == 0) { std::copy (input, input + n, l); std::copy (input, input + n, r); return; }
        const float frac = 0.25f * (float) (obj % 4);
        const int64_t start = pos + (int64_t) obj * 977;
        for (int i = 0; i < n; ++i) {
            const int64_t p = start + i;
            const float a = c.source[p % c.source_len], b = c.source[(p + 1) % c.source_len];
            const int64_t w = p % kWindow, edge = std::min (w, kWindow - 1 - w);
            const float fade = edge < kFade ? (float) edge / (float) kFade : 1.0f;
            const float v = (a + frac * (b - a)) * fade;
            l[i] = v; r[i] = v;
        }
    }
    void run (int32_t obj) {
        auto& b = bufs[(size_t) obj];
        float* ch[2] = { b.ch[0].data(), b.ch[1].data() };
        renderSource (obj, ch[0], ch[1]);
        c.process_chain (c.ctx, obj, ch, c.block);
        const float g = 0.05f + 0.001f * (float) (obj % 7), pan = (float) (obj % 5) * 0.2f - 0.4f;
        const float gl = g * (1.0f - pan), gr = g * (1.0f + pan);
        for (int i = 0; i < c.block; ++i) { ch[0][i] = ch[0][i] * gl; ch[1][i] = ch[1][i] * gr; }
    }
    void sumStem (int32_t st) {
        auto& out = stems[(size_t) st];
        for (auto& x : out.ch) std::fill (x.begin(), x.end(), 0.f);
        for (int o = st; o < c.objects; o += c.stems)
            for (int k = 0; k < 2; ++k) {
                float* d = out.ch[k].data(); const float* s = bufs[(size_t) o].ch[k].data();
                for (int i = 0; i < c.block; ++i) d[i] += s[i];
            }
    }
    void drain() {
        for (;;) {
            const uint64_t t = ticket.v.fetch_add (1, std::memory_order_acq_rel);
            const auto e = (uint32_t) (t >> 32); const auto obj = (int32_t) (t & 0xffffffffu);
            if (obj >= c.objects) return;
            run (obj);
            const int st = obj % c.stems;
            if (stemLeft[(size_t) st].v.fetch_sub (1, std::memory_order_acq_rel) == 1) sumStem (st);
            if (remaining.v.fetch_sub (1, std::memory_order_acq_rel) == 1) {
                done.v.store (e, std::memory_order_release);
                os_sync_wake_by_address_any (&done.v, 4, OS_SYNC_WAKE_BY_ADDRESS_NONE);
            }
        }
    }
    void worker (int w) {
        c.thread_start (c.ctx, w);
        uint32_t seen = 0;
        while (! quit.load (std::memory_order_relaxed)) {
            const uint32_t e = epoch.v.load (std::memory_order_acquire);
            if (e == seen) { waitChange (epoch.v, seen, c.spin); continue; }
            seen = e;
            drain();
        }
        c.thread_stop (c.ctx, w);
    }
    void process (int64_t p, const float* in, float* const out[2]) {
        pos = p; input = in;
        for (int st = 0; st < c.stems; ++st) {
            const int n = (c.objects - st + c.stems - 1) / c.stems;
            stemLeft[(size_t) st].v.store (n, std::memory_order_relaxed);
            if (n <= 0) sumStem (st);
        }
        remaining.v.store (c.objects, std::memory_order_relaxed);
        const uint32_t e = epoch.v.load (std::memory_order_relaxed) + 1;
        ticket.v.store ((uint64_t) e << 32, std::memory_order_release);
        epoch.v.store (e, std::memory_order_release);
        if (c.objects > 1) os_sync_wake_by_address_all (&epoch.v, 4, OS_SYNC_WAKE_BY_ADDRESS_NONE);
        drain();
        waitUntil (done.v, e, c.spin);
        for (int k = 0; k < 2; ++k) {
            std::fill (out[k], out[k] + c.block, 0.f);
            for (auto& st : stems) for (int i = 0; i < c.block; ++i) out[k][i] += st.ch[k][(size_t) i];
        }
    }
};
} // namespace

extern "C" {
void* oecpp_create (const OEConfig* c) { return new Engine (*c); }
int32_t oecpp_process (void* e, int64_t pos, const float* in, float* l, float* r, uint64_t) {
    float* const out[2] = { l, r };
    ((Engine*) e)->process (pos, in, out);
    return 0;
}
void oecpp_destroy (void* e) { delete (Engine*) e; }
double oecpp_ffi_ns (void (*cb)(void*, int32_t, float* const*, int32_t), void* ctx, int64_t iters) {
    float* ch[2] = {};
    mach_timebase_info_data_t tb; mach_timebase_info (&tb);
    const uint64_t t0 = mach_absolute_time();
    for (int64_t i = 0; i < iters; ++i) cb (ctx, (int32_t) i, ch, 64);
    return (double) (mach_absolute_time() - t0) * tb.numer / tb.denom / (double) iters;
}
}
