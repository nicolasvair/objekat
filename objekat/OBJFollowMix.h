//
//  OBJFollowMix.h
//  objekat
//
//  What a SEND takes from the mix of its object and of the groups above it (M-MIX-14, S-MIX-12, S-MIX-16).
//
//  A send that taps before the fader copies a signal no volume has touched: it lays the volume and the pan on its copy
//  itself, from an `ObjFollowMix`, the values of ONE object as the model holds them. They are not read off the
//  object's own fader: that one also carries the listening (a mute or a solo pushes it to -96 dB), and a solo of the aux
//  silences the groups while their children's sends must go on.
//
//  A child's send that leaves its group skips the group altogether: it goes through one `ObjFollowStep` per group on its
//  way, nearest first — the group's window and fades, always, then its volume and pan when the send follows them.
//

#pragma once

#include <atomic>
#include <deque>
#include <memory>
#include <vector>
#include <tracktion_engine/tracktion_engine.h>
#include "OBJWindowFadePlugin.h"

namespace tracktion { inline namespace engine {

/// A pointer the main thread replaces and the audio thread reads: what is replaced stays alive a few seconds.
template <typename T>
class ObjKeptAlive
{
public:
    void set (std::shared_ptr<T> next)
    {
        const auto now = juce::Time::getMillisecondCounter();
        while (! retired.empty() && now - retired.front().second > 5000) retired.pop_front();
        if (current) retired.emplace_back (std::move (current), now);
        current = std::move (next);
        raw.store (current.get(), std::memory_order_release);
    }

    const std::shared_ptr<T>& get() const noexcept          { return current; }     ///< Main thread.
    T* live() const noexcept                                { return raw.load (std::memory_order_acquire); }

private:
    std::shared_ptr<T> current;
    std::deque<std::pair<std::shared_ptr<T>, juce::uint32>> retired;
    std::atomic<T*> raw { nullptr };
};

//==============================================================================
class ObjFollowMix
{
public:
    struct Point { double t; float v, c; bool operator== (const Point& o) const { return t == o.t && v == o.v && c == o.c; } };
    struct Curves { std::vector<Point> gain, pan; };

    void setValues (float dB, float p) noexcept             { gainDb.store (dB); pan.store (p); }

    void setCurves (std::vector<Point> g, std::vector<Point> p)
    {
        const auto& now = curves.get();
        if (now == nullptr ? g.empty() && p.empty() : now->gain == g && now->pan == p)
            return;
        curves.set (std::make_shared<Curves> (Curves { std::move (g), std::move (p) }));
    }

    /// A frozen twin, for a render.
    std::shared_ptr<ObjFollowMix> copy() const
    {
        auto m = std::make_shared<ObjFollowMix>();
        m->setValues (gainDb.load(), pan.load());
        if (auto& c = curves.get()) m->curves.set (std::make_shared<Curves> (*c));
        return m;
    }

    /// The two gains at the time `t` of the object, in seconds.
    std::pair<float, float> gains (double t) const
    {
        const auto* c = curves.live();
        const float dB = c != nullptr && ! c->gain.empty() ? valueAt (c->gain, t) : gainDb.load (std::memory_order_relaxed);
        const float p  = c != nullptr && ! c->pan.empty()  ? valueAt (c->pan, t)  : pan.load (std::memory_order_relaxed);
        const float g  = dB <= -96.0f ? 0.0f : dbToGain (juce::jmin (40.0f, dB));
        float l = 1.0f, r = 1.0f;
        getGainsFromVolumeFaderPositionAndPan (decibelsToVolumeFaderPosition (0.0f), juce::jlimit (-1.0f, 1.0f, p),
                                               getDefaultPanLaw(), l, r);
        return { g * l, g * r };
    }

private:
    std::atomic<float> gainDb { 0.0f }, pan { 0.0f };
    ObjKeptAlive<Curves> curves;

    /// The points are the ones the engine's own curves get (@see EditViewModel.modelCurvePoints): straight
    /// segments, or steps (c = 1 holds then jumps, c = -1 jumps at once).
    static float valueAt (const std::vector<Point>& pts, double t)
    {
        auto next = std::upper_bound (pts.begin(), pts.end(), t, [] (double x, const Point& p) { return x < p.t; });
        if (next == pts.begin()) return next->v;
        const auto& a = *(next - 1);
        if (next == pts.end() || a.c >= 1.0f) return a.v;
        if (a.c <= -1.0f || next->t <= a.t) return next->v;
        return a.v + (next->v - a.v) * (float) ((t - a.t) / (next->t - a.t));
    }
};

//==============================================================================
/// One stage of the way of a send: the object's own mix, or a group above it.
struct ObjFollowStep
{
    EditItemID group;                               ///< The group's container; invalid = the sender itself.
    std::shared_ptr<ObjFollowMix> mix;
    ObjWindowFadePlugin::Ptr window;                ///< A group's. The sender's own is the send's envelope source.
    std::atomic<bool> followed { true };

    void prepare (double sr)
    {
        left.reset (sr, rampSeconds); right.reset (sr, rampSeconds);
        snap = true;
    }

    /// The mix, smoothed as the object's own fader smooths it (@see ObjGainPlugin): the value is read every 128 samples.
    void applyMix (juce::AudioBuffer<float>& buffer, int start, int n, double t, double sr)
    {
        const bool on = followed.load (std::memory_order_relaxed);
        if (mix == nullptr) return;

        for (int done = 0; done < n; )
        {
            const int k = juce::jmin (128, n - done);
            const auto [l, r] = on ? mix->gains (t + done / sr) : std::pair<float, float> { 1.0f, 1.0f };
            const bool silent = l == 0.0f && r == 0.0f;

            if (l != askedL || r != askedR || snap)
            {
                const bool fast = silent || wasSilent;       // a level that leaves or reaches silence: 5 ms (S-MIX-08)
                if (snap)              { left.setCurrentAndTargetValue (l); right.setCurrentAndTargetValue (r); }
                else if (fast != isFast) { retime (left, sr, fast); retime (right, sr, fast); }
                isFast = snap ? false : fast;
                if (snap) { retime (left, sr, false); retime (right, sr, false); }
                snap = false; wasSilent = silent; askedL = l; askedR = r;
            }

            left.setTargetValue (l); right.setTargetValue (r);
            left.applyGain (buffer.getWritePointer (0, start + done), k);
            if (buffer.getNumChannels() > 1) right.applyGain (buffer.getWritePointer (1, start + done), k);
            done += k;
        }
    }

    /// Audio thread: the group was not being played just before (its child's window opens, the head jumped): no glide.
    void continueFrom (int64_t reference, int n)
    {
        if (reference != expected) snap = true;
        expected = reference + n;
    }

private:
    juce::SmoothedValue<float> left { 1.0f }, right { 1.0f };
    float askedL = 1.0f, askedR = 1.0f;
    bool snap = true, isFast = false, wasSilent = false;
    int64_t expected = -1;

    static constexpr double rampSeconds = 0.05, cutSeconds = 0.005;

    static void retime (juce::SmoothedValue<float>& s, double sr, bool fast)
    {
        const float now = s.getCurrentValue(), aim = s.getTargetValue();
        s.reset (sr, fast ? cutSeconds : rampSeconds);
        s.setCurrentAndTargetValue (now);
        s.setTargetValue (aim);
    }
};

using ObjFollowSteps = std::vector<std::shared_ptr<ObjFollowStep>>;

}} // namespace tracktion { inline namespace engine }
