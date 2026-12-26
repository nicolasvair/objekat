//
//  OBJPluginProbe.h
//  objekat
//
//  What OBJEKAT does AROUND a plugin, through the probe of engine patch 0045
//  (`te::Plugin::ObjProbe`, called by PluginNode::process just before and just after the plugin):
//
//    • the TRIMS — an input gain before the plugin and an output gain after it, in dB, the pair the
//      editor bar's coupled gesture moves (+n in / −n out) — and the COMPENSATION, a third gain after
//      the output trim, which the gain match sets and nothing else (the coupled gesture keeps it).
//      Ramped over one block at every change, so a gesture never clicks. Applied live AND in a
//      render (an export must sound like what was heard), never in bypass (the patch only calls a
//      probe while the plugin really processes — a bypass bypasses its trims with it).
//    • the MEASUREMENT for the gain match — taken only while the plugin really processes (never in
//      OBJEKAT's bypass, never while its own bypass parameter is on) — the K-weighted energy (ITU-R BS.1770, the K-weighting of
//      OBJLoudness.h, so the bar and the export's loudness speak the same unit) of what ENTERS the
//      plugin before its input trim, and of what LEAVES it AFTER its output trim and before the
//      compensation (so the match compensates what the trims did too). Only while the
//      app asked for it (the editor bar is open) and never during an offline render. Sub-blocks of
//      ~100 ms go into a ring the main thread reads without a lock.
//
//  Ownership. The engine side keeps one `OBJProbeState` per plugin KEY (the model's id), shared
//  with the probe installed on whatever instance currently carries that key: an instance rebuilt
//  (an undo that reloads, a chain recompiled) gets a new probe on the SAME state, so its trims hold.
//  A render clone gets a probe on a COPY of the gains, measuring nothing.
//
//  Audio thread: no lock, no allocation, nothing that could. The K-weighting coefficients are
//  recomputed (plain arithmetic) when the sample rate changes.
//

#pragma once

#include <atomic>
#include <memory>
#include <cmath>
#include "OBJProbeMeasure.h"

/// The engine's probe. One per plugin INSTANCE (the patch installs it once and keeps it as long
/// as the instance lives), holding the key's shared state.
class OBJPluginProbe final : public tracktion::engine::Plugin::ObjProbe {
public:
    /// `measures` false for a render clone: it applies the gains and never feeds the ring.
    OBJPluginProbe(std::shared_ptr<OBJProbeState> s, bool measures)
        : owner(std::move(s)), canMeasure(measures) {
        current.store(owner.get());
        OBJProbeState* const state = owner.get();
        // Start AT the target: an instance born mid-session (a rebuild) or a render clone must not
        // fade its trims in from unity over its first block.
        currentIn  = state->inGain.load();
        currentOut = state->outGain.load();
        currentComp = state->compGain.load();
    }

    /// Main thread. The instance now carries ANOTHER key (an instance taken back from the parking under a new
    /// plugin, @see OBJEngineCore takeParkedPluginMatching:): its probe follows that key's state, so the old
    /// plugin's trims stop applying and the new one's apply. The previous state stays alive in the engine's
    /// map (never erased), so a block still reading it finishes safely. The ramps glide to the new gains.
    void retarget(std::shared_ptr<OBJProbeState> s) noexcept {
        if (!s || s.get() == owner.get()) return;
        owner = std::move(s);
        current.store(owner.get(), std::memory_order_release);
    }

    OBJProbeState* stateForMainThread() const noexcept { return owner.get(); }

    void objBeforePlugin(juce::AudioBuffer<float>& b, double sampleRate, bool isRendering) noexcept override {
        OBJProbeState* const state = current.load(std::memory_order_acquire);
        const int n = b.getNumSamples();
        if (n <= 0) return;
        measure.before(state, b.getArrayOfReadPointers(), b.getNumChannels(), n, sampleRate, canMeasure && !isRendering);
        applyRamp(b, currentIn, state->inGain.load(std::memory_order_relaxed));
    }

    void objAfterPlugin(juce::AudioBuffer<float>& b, double, bool) noexcept override {
        OBJProbeState* const state = current.load(std::memory_order_acquire);
        const int n = b.getNumSamples();
        if (n <= 0) return;
        applyRamp(b, currentOut, state->outGain.load(std::memory_order_relaxed));
        measure.after(state, b.getArrayOfReadPointers(), b.getNumChannels(), n);
        applyRamp(b, currentComp, state->compGain.load(std::memory_order_relaxed));
    }

private:
    std::shared_ptr<OBJProbeState> owner;              // main thread
    std::atomic<OBJProbeState*>    current { nullptr }; // what the audio thread reads
    const bool canMeasure;
    float currentIn = 1.0f, currentOut = 1.0f, currentComp = 1.0f;
    OBJProbeMeasure measure;

    static void applyRamp(juce::AudioBuffer<float>& b, float& current, float target) noexcept {
        if (current == target) {
            if (target != 1.0f) b.applyGain(target);
            return;
        }
        b.applyGainRamp(0, b.getNumSamples(), current, target);
        current = target;
    }
};
