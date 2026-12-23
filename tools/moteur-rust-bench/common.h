// Banc de latence — ce que partagent le banc, l'hôte de plugins et le ping-pong.
#pragma once
#include <CoreFoundation/CoreFoundation.h>
#include <AudioToolbox/AudioWorkInterval.h>
#include <dlfcn.h>
#include <mach/mach.h>
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <os/clock.h>
#include <os/os_sync_wait_on_address.h>
#include <os/workgroup.h>
#include <pthread.h>
#include <spawn.h>
#include <unistd.h>
#include <atomic>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

extern "C" int __ulock_wait2 (uint32_t op, void* addr, uint64_t value, uint64_t timeoutNs, uint64_t value2);
extern "C" int __ulock_wake (uint32_t op, void* addr, uint64_t wakeValue);

namespace mrb {

constexpr int kMaxBlock = 256;

inline mach_timebase_info_data_t timebase() {
    static mach_timebase_info_data_t tb = [] { mach_timebase_info_data_t t; mach_timebase_info (&t); return t; }();
    return tb;
}
inline double ticksToMs (uint64_t t) { return (double) t * timebase().numer / timebase().denom / 1.0e6; }
inline uint64_t msToTicks (double ms) { return (uint64_t) (ms * 1.0e6 * timebase().denom / timebase().numer); }

inline void makeRealtime (double periodMs) {
    thread_time_constraint_policy_data_t p;
    p.period = (uint32_t) msToTicks (periodMs);
    p.computation = (uint32_t) msToTicks (periodMs * 0.5);
    p.constraint = (uint32_t) msToTicks (periodMs);
    p.preemptible = 1;
    thread_policy_set (pthread_mach_thread_np (pthread_self()), THREAD_TIME_CONSTRAINT_POLICY,
                       (thread_policy_t) &p, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
}
// Dénormaux à zéro : le même réglage partout, sinon l'hôte et le banc ne rendraient pas les mêmes bits.
inline void flushDenormals() {
   #if defined (__arm64__)
    __builtin_arm_wsr64 ("fpcr", __builtin_arm_rsr64 ("fpcr") | (1ull << 24));
   #endif
}

// kind 0 : os_sync (14.4+) ; 1 : __ulock (privé, plus ancien). Toujours entre processus ici.
inline void sleepShared (std::atomic<uint32_t>& a, uint32_t v, uint64_t ns, int kind) {
    if (kind == 0) os_sync_wait_on_address_with_timeout (&a, v, 4, OS_SYNC_WAIT_ON_ADDRESS_SHARED, OS_CLOCK_MACH_ABSOLUTE_TIME, ns);
    else __ulock_wait2 (3 | 0x01000000u, &a, v, ns, 0);
}
inline void wakeShared (std::atomic<uint32_t>& a, int kind) {
    if (kind == 0) os_sync_wake_by_address_any (&a, 4, OS_SYNC_WAKE_BY_ADDRESS_SHARED);
    else __ulock_wake (3 | 0x01000000u, &a, 0);
}
inline void relax() {
   #if defined (__arm64__)
    __builtin_arm_yield();
   #endif
}
inline void waitChangeShared (std::atomic<uint32_t>& a, uint32_t v, int spin, int kind) {
    for (int i = 0; i < spin; ++i) { if (a.load (std::memory_order_acquire) != v) return; relax(); }
    sleepShared (a, v, 100'000'000ull, kind);
}

// --- mémoire partagée : une région par hôte ---------------------------------------------------
struct alignas (64) Slot {
    alignas (64) std::atomic<uint32_t> sreq { 0 };
    alignas (64) std::atomic<uint32_t> sdone { 0 };
    alignas (64) float in[2][kMaxBlock];
    float out[2][kMaxBlock];
};
struct Region {
    int32_t numSlots = 0;
    std::atomic<int32_t> ready { 0 }, quit { 0 }, dead { 0 };
    char error[256] = {};
    alignas (64) std::atomic<uint32_t> req { 0 };
    alignas (64) std::atomic<uint32_t> done { 0 };
    alignas (64) std::atomic<uint64_t> ticket { 0 };
    alignas (64) std::atomic<int32_t> remaining { 0 };
    alignas (64) Slot slots[1];
};
inline size_t regionBytes (int n) { return offsetof (Region, slots) + sizeof (Slot) * (size_t) (n < 1 ? 1 : n); }

inline const char* argVal (const char* arg, const char* key) {
    const size_t n = strlen (key);
    return strncmp (arg, key, n) == 0 ? arg + n : nullptr;
}

} // namespace mrb
