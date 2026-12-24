//
//  OBJRustTaps.h
//  What the app reads of a chain while it plays: levels (engine/src/meter.rs) and, around a plugin, the loudness of what
//  enters and leaves it (@see OBJProbeMeasure.h). Included by OBJRustEngine.mm, before its @implementation.
//
//  One per engine, and nothing in it is ever freed: a graph on its way out may still write to a meter whose plugin has gone.
//  Made and read on the main thread, written by the audio ones through atomics.
//
#pragma once
#include "../OBJProbeMeasure.h"

struct OBJRustEar { OBJProbeState state; OBJProbeMeasure measure; std::atomic<double>* sr = nullptr; bool asked = false; };

struct OBJRustTaps : oprust::Taps {
    struct Level { void* meter = op_meter_create(); double readAt = 0; float value = 0; };
    std::map<juce::String, Level> plugins, stems; std::map<juce::String, std::unique_ptr<OBJRustEar>> ears;
    std::map<std::string, std::set<juce::String>> owners; std::set<juce::String> wanted; std::atomic<double> sr { 48000 };

    void* meter(const juce::String& k) override { auto [it, fresh] = plugins.try_emplace(k); if (fresh) op_meter_on(it->second.meter, wanted.count(k) > 0); return it->second.meter; }
    void* stem(const juce::String& k) override { auto [it, fresh] = stems.try_emplace(k); if (fresh) op_meter_on(it->second.meter, 1); return it->second.meter; }
    void* ear(const juce::String& k) override { auto& e = ears[k]; if (!e) { e = std::make_unique<OBJRustEar>(); e->sr = &sr; } return e.get(); }
    OBJRustEar& listen(const juce::String& k) { auto* e = (OBJRustEar*) ear(k); e->asked = true; return *e; }

    /// Each owner gives the COMPLETE set of what it shows; what is measured is the union. The graph is not touched.
    void want(const std::string& owner, std::set<juce::String> keys) {
        if (keys.empty()) owners.erase(owner); else owners[owner] = std::move(keys);
        std::set<juce::String> all; for (auto& [o, k] : owners) all.insert(k.begin(), k.end());
        all.swap(wanted); for (auto& [k, l] : plugins) op_meter_on(l.meter, wanted.count(k) > 0);
    }
    /// Another card, another clock. Nobody plays at this instant.
    void restart(double rate) { sr = rate; for (auto* m : { &plugins, &stems }) for (auto& [k, l] : *m) { op_meter_clear(l.meter); l.value = 0; } }

    static void hear(void* ear, int32_t after, float gain, const float* const* ch, int32_t n) {
        auto& e = *(OBJRustEar*) ear;
        if (after) e.measure.after(&e.state, ch, 2, n, gain); else e.measure.before(&e.state, ch, 2, n, e.sr->load(std::memory_order_relaxed), true);
    }
};
