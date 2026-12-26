//
//  OBJOverload.h
//  objekat
//
//  The sound cut because the computer cannot keep up (S-AUD-06). Above 98 % of the time a block lasts, the engine gives
//  up the next block; each one is counted here, on the audio thread, and read by the interface (I-AUD-08). One card
//  per process, hence one counter.
//

#pragma once

#include <atomic>

namespace objoverload {
/// Share of a block's duration beyond which the sound is cut. Moved by a test only (`debug.audio_load_limit`).
inline std::atomic<double>& limit() { static std::atomic<double> v { 0.98 }; return v; }
/// Blocks cut since the launch.
inline std::atomic<unsigned long long>& cuts() { static std::atomic<unsigned long long> n { 0 }; return n; }
/// Audio thread: one block given up.
inline void blockCut() { cuts().fetch_add(1, std::memory_order_relaxed); }
/// Audio thread, for the engine that cuts by itself: `usage` is what the block that ends has cost; above the limit, it
/// gives up the next one.
inline void blockEnded(double usage) { if (usage > limit().load(std::memory_order_relaxed)) blockCut(); }
}
