//
//  OBJVirtualAudioDevice.h
//  objekat
//
//  A VIRTUAL sound card, for testing audio with no hardware: `--virtual-audio[=in:4,out:2,sr:48000,
//  bs:256,inlat:64,outlat:96]`. It is a real `juce::AudioIODeviceType` ("OBJ Virtual") whose device
//  calls the audio callback from a thread paced against the wall clock — one block every
//  `bs / sr` seconds, scheduled on ABSOLUTE deadlines so the cadence does not drift. Playback, the
//  input meters, monitoring and recording are therefore testable headless, at real-time speed, on a
//  machine with no interface (or one we do not want to touch).
//
//  INPUTS are synthetic, one signal per input channel, changed live from the command API
//  (`audio.virtual.set_input`):
//
//      silence    zeros (the default)
//      sine       amp * sin(2 pi f t); the phase is continuous across a change of frequency
//      impulse    a single sample of value `amp`, every `period` seconds (the first one at once)
//      loopback   the output's first active channel, DELAYED by `loopbackDelaySamples()` — what a
//                 cable from the output to this input would bring back
//
//  THE LATENCY MODEL, the one place to read it. `getInputLatencyInSamples` / `getOutputLatencyInSamples`
//  announce `inlat` / `outlat` PLUS one block each, the way JUCE's CoreAudio device does (it returns
//  deviceLatency + safetyOffset + framesInBuffer + streamLatency: the buffer is INCLUDED). A real round
//  trip is one buffer on the way out, the latencies, and one buffer on the way in, so the loopback
//  delay is  2 * bs + inlat + outlat  (never less than a block: a block-based callback cannot hand
//  back samples it has not produced yet) — which is exactly the sum of the two ANNOUNCED figures. A
//  host that compensates the way a real card needs it lands on that figure by adding the two;
//  `audio.virtual.status` reports it as `loopback_delay` and the announced ones as
//  `announced_input_latency` / `announced_output_latency`.
//
//  THE DEVICE LIVES IN THE PROCESS ONLY. It must never reach ~/Library/objekat/Settings.xml, or the
//  next normal launch would look for a card that does not exist: the engine's settings writer
//  drops every device setting while `--virtual-audio` is on.
//
//  Header only.
//

#pragma once

#include <juce_audio_devices/juce_audio_devices.h>
#include <algorithm>
#include <array>
#include <functional>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <string>
#include <thread>
#include <vector>
#include "Shared/OBJAggregateDevice.h"

namespace objvirtual {

/// The device type's name, and the name of its one device (input and output share it, so that
/// "open the inputs of the output device" — `setup.inputDeviceName = setup.outputDeviceName` — works
/// exactly as on a card that has both).
inline const char* cardName() { return "OBJ Virtual"; }

/// The SECOND card (`in2:N`): an input-only card with its own N channels, to test an input card that is
/// not the output card. Its name is also its UID.
inline const char* secondCardName() { return "OBJ Virtual In 2"; }

/// The second OUTPUT card (`out2:N`): N outputs, no input, to test a change of card and a card that goes away.
inline const char* secondOutCardName() { return "OBJ Virtual Out 2"; }

constexpr int kMaxInputs = 64;

/// What `--virtual-audio=...` asks for. Defaults are the plan's: 4 in, 2 out, 48 kHz, 256 frames,
/// 64 / 96 frames of announced latency.
struct Config {
    int    numIn       = 4;
    int    numOut      = 2;
    /// `in2:N`: an INPUT-ONLY second card of N channels ("OBJ Virtual In 2"). The signals of its channels
    /// follow those of the main card: channel c of the second card is `inputs[numIn + c]`.
    int    numIn2      = 0;
    /// `out2:N`: an OUTPUT-ONLY second card of N channels ("OBJ Virtual Out 2"), at the rate `sr2:`.
    int    numOut2     = 0;
    double sampleRate  = 48000.0;
    double sampleRate2 = 48000.0;
    int    blockSize   = 256;
    int    inLatency   = 64;
    int    outLatency  = 96;
    /// `splitin:1`: the card says its inputs live on ANOTHER device that has the same name — the AirPods
    /// layout (a speaker and a microphone, two CoreAudio devices, one name). The engine refuses to open
    /// them (`-openAudioInputs`, same test as on a real card), which makes that refusal reachable with
    /// no hardware. Nothing else changes: the card still has its inputs, they are just never opened.
    bool   splitIn     = false;
    /// `hfp:1`: the SECOND card plays a Bluetooth headset's microphone. Opening it is not instant: the engine
    /// starts the pre-switch, and the card answers with a BURST of device-list changes (the system's way of
    /// republishing a headset that changes profile) before it settles. Reachable with no headset at all.
    bool   hfp         = false;
    /// `hfpdrop:1`: ... and the second OUTPUT card is that headset's other half: it leaves the list for half a second of the
    /// burst, the way AirPods republish their speaker with their microphone.
    bool   hfpDrop     = false;
    /// `group:1`: the second OUTPUT card is itself a group of devices (AirPlay): no aggregate can hold it.
    bool   group       = false;
    /// `insr2:`: the ONE rate the second input card offers (a headset's microphone); 0 = the usual ones.
    double inRate2     = 0;
};

/// "in:4,out:2,in2:0,sr:48000,bs:256,inlat:64,outlat:96,splitin:0" — every key optional, unknown keys and malformed
/// values ignored (a typo must not turn a test run into a failure to start). The rate must be one the
/// device lists (`availableRates()`), anything else keeps the default.
inline std::vector<double> availableRates()  { return { 44100.0, 48000.0, 88200.0, 96000.0 }; }
inline std::vector<int>    availableBlocks() { return { 32, 64, 128, 256, 512, 1024, 2048 }; }

inline Config parseConfig(const std::string& spec)
{
    Config c;
    size_t pos = 0;
    while (pos <= spec.size()) {
        size_t end = spec.find(',', pos);
        if (end == std::string::npos) end = spec.size();
        const std::string item = spec.substr(pos, end - pos);
        pos = end + 1;
        const size_t colon = item.find(':');
        if (colon == std::string::npos) continue;
        const std::string key = item.substr(0, colon);
        const double v = std::atof(item.c_str() + colon + 1);
        if (key == "in")          c.numIn      = std::max(0, std::min(kMaxInputs, (int) v));
        else if (key == "out")    c.numOut     = std::max(1, std::min(32, (int) v));
        else if (key == "in2")    c.numIn2     = std::max(0, std::min(kMaxInputs, (int) v));
        else if (key == "out2")   c.numOut2    = std::max(0, std::min(32, (int) v));
        else if (key == "sr" || key == "sr2") {
            for (double r : availableRates()) if (std::fabs(r - v) < 0.5) (key == "sr" ? c.sampleRate : c.sampleRate2) = r;
        }
        else if (key == "bs") {
            for (int b : availableBlocks()) if (b == (int) v) c.blockSize = b;
        }
        else if (key == "inlat")  c.inLatency  = std::max(0, (int) v);
        else if (key == "outlat") c.outLatency = std::max(0, (int) v);
        else if (key == "splitin") c.splitIn   = v != 0.0;
        else if (key == "hfp")     c.hfp       = v != 0.0;
        else if (key == "hfpdrop") c.hfpDrop   = v != 0.0;
        else if (key == "group")   c.group     = v != 0.0;
        else if (key == "insr2")   c.inRate2   = std::max(0.0, v);
    }
    c.numIn2 = std::min(c.numIn2, kMaxInputs - c.numIn);       // the signals are shared: 64 channels in all
    return c;
}

enum class Signal : int { silence = 0, sine = 1, impulse = 2, loopback = 3 };

inline const char* signalName(Signal s)
{
    switch (s) {
        case Signal::silence:  return "silence";
        case Signal::sine:     return "sine";
        case Signal::impulse:  return "impulse";
        case Signal::loopback: return "loopback";
    }
    return "silence";
}

inline bool parseSignal(const std::string& s, Signal& out)
{
    for (Signal k : { Signal::silence, Signal::sine, Signal::impulse, Signal::loopback })
        if (s == signalName(k)) { out = k; return true; }
    return false;
}

/// One input channel's signal. Written by the command thread, read by the audio thread: every field
/// is an atomic, so a change lands between two samples at worst and never needs a lock.
struct ChannelSignal {
    std::atomic<int>    kind   { (int) Signal::silence };
    std::atomic<double> freq   { 440.0 };
    std::atomic<double> amp    { 0.5 };
    std::atomic<double> period { 1.0 };      // seconds between two impulses
};

/// The configuration and the live signals, shared between the device (audio thread) and the bridge.
/// A function-local static: constructed on first use, never destroyed before the audio thread stops.
struct State {
    Config config;
    bool   active = false;                   // `--virtual-audio` was given (and audio is not disabled)
    std::array<ChannelSignal, kMaxInputs> inputs;
    /// Set by the card type while it exists: tells the audio device manager that the device list changed (what
    /// CoreAudio does when a headset republishes). Main thread only.
    std::function<void()> fireDeviceChange;
    /// `audio.virtual.set_present`: the second card can be "unplugged" and "plugged back" (the list it publishes and
    /// the devices it creates follow). Main thread only.
    bool secondPresent = true;
    /// `audio.virtual.capture`: what the card plays on one pair (the first unless asked), interleaved, laid here while `captureAt` >= 0.
    /// Sized on the main thread before it is armed; the audio thread only writes in it, and stops by itself at the end.
    std::vector<float> capture;
    std::atomic<int64_t> captureAt { -1 };
    std::atomic<int> capturePair { 0 };
    std::atomic<bool> capturing { false };
    bool secondOutPresent = true;
    /// The rate each card runs at (main, second output, second input), kept while it is not open, like a real card's.
    /// 0 = the configuration's. Main thread.
    double cardRate[3] = { 0, 0, 0 };
    /// `audio.virtual.set_present` with `broken`: the second output card is listed and does not open. Main thread.
    bool secondOutBroken = false;
    /// The virtual aggregate that is up: its name, empty when there is none, and its two cards (names). Main thread.
    std::string aggregateName, aggregateOut, aggregateIn;
    /// The clicks the card has let out on its first channel, and when each is HEARD (the buffer and the output latency later):
    /// a player's note is laid on the sound, not on what the engine is computing (@see waitForClick).
    std::atomic<int64_t> clicks { 0 };
    std::array<std::atomic<int64_t>, 64> clickHeard {};     // steady_clock, by click number modulo 64
};

inline State& state() { static State s; return s; }

// MARK: What an aggregate is made of (@see Shared/OBJAggregateDevice.h: the same four questions, asked of the virtual cards)

inline bool describe(const std::string& name, objaggregate::Card& c)
{
    auto& st = state();
    if (name == cardName())               c = { name, name, st.config.numIn, st.config.numOut };
    else if (name == secondCardName()    && st.config.numIn2 > 0  && st.secondPresent)    c = { name, name, st.config.numIn2, 0 };
    else if (name == secondOutCardName() && st.config.numOut2 > 0 && st.secondOutPresent) c = { name, name, 0, st.config.numOut2 };
    else return false;
    return true;
}

inline std::vector<double> ratesOf(const std::string& name)
{
    return name == secondCardName() && state().config.inRate2 > 0 ? std::vector<double> { state().config.inRate2 } : availableRates();
}

/// The rate a card runs at (each keeps its own while it is not open).
inline double& rateSlotOf(const std::string& name) { return state().cardRate[name == secondCardName() ? 2 : name == secondOutCardName() ? 1 : 0]; }

inline double rateOf(const std::string& name)
{
    if (const double r = rateSlotOf(name); r > 0) return r;
    const auto& c = state().config;
    return name == secondCardName() ? (c.inRate2 > 0 ? c.inRate2 : 48000.0) : name == secondOutCardName() ? c.sampleRate2 : c.sampleRate;
}

inline bool setRate(const std::string& name, double rate)
{
    for (double r : ratesOf(name)) if (std::fabs(r - rate) < 0.5) { rateSlotOf(name) = r; return true; }
    return false;
}

inline bool isGroup(const std::string& name) { return state().config.group && name == secondOutCardName(); }

inline objaggregate::Live createAggregate(const objaggregate::Card& out, const objaggregate::Card& in, int serial, std::string& error)
{
    if (out.uid == in.uid || isGroup(out.uid) || isGroup(in.uid)) { error = "the aggregate device did not show the channels of its sub-devices"; return {}; }
    auto& st = state();
    st.aggregateName = objaggregate::makeName((int) getpid(), serial);
    st.aggregateOut = out.uid;
    st.aggregateIn = in.uid;
    return { (AudioObjectID) serial, st.aggregateName, st.aggregateName };
}

inline void destroyAggregate(objaggregate::Live& h)
{
    if (h.name == state().aggregateName) state().aggregateName.clear();
    h = {};
}

/// Sleeps short, then spins the last millisecond and a half: a long sleep wakes up to a tenth of its length late.
inline void waitExactly(std::chrono::steady_clock::time_point t)
{
    using ms = std::chrono::duration<double, std::milli>;
    for (;;) {
        const double left = ms(t - std::chrono::steady_clock::now()).count();
        if (left <= 0) return;
        if (left > 1.5) std::this_thread::sleep_for(ms(std::min(0.5, left - 1.5)));
    }
}

/// The moment the click number `n` is heard (the first since the launch is 0); gives up after 30 s. Any thread but the audio's.
inline std::chrono::steady_clock::time_point waitForClick(int64_t n)
{
    auto& st = state();
    const auto limit = std::chrono::steady_clock::now() + std::chrono::seconds(30);
    while (st.clicks.load(std::memory_order_acquire) <= n && std::chrono::steady_clock::now() < limit)
        std::this_thread::sleep_for(std::chrono::microseconds(200));
    return std::chrono::steady_clock::time_point(std::chrono::steady_clock::duration(st.clickHeard[(size_t) (n % 64)].load()));
}

/// Samples between an output frame leaving the callback and coming back on a `loopback` input: two
/// buffers (one each way) plus the announced latencies. @see the latency model in the file header.
inline int loopbackDelaySamples(const Config& c, int blockSize)
{
    return 2 * blockSize + c.inLatency + c.outLatency;
}

//==============================================================================
class OBJVirtualAudioDevice : public juce::AudioIODevice
{
public:
    /// `inputCard`: 0 = no inputs, 1 = the main card's, 2 = the second card's (`in2:`). `aggregate`: the name of the aggregate
    /// of the two, empty for a plain card. Its channels are laid as the system lays them (@see objaggregate::window): the input
    /// card's first, on both sides. Its outputs before `outputFirst` are the input card's own: nobody hears them.
    OBJVirtualAudioDevice(const Config& cfg, int inputCard, int outputCard, const std::string& aggregate = {})
        : juce::AudioIODevice(! aggregate.empty() ? aggregate.c_str() : outputCard == 2 ? secondOutCardName() : cardName(), cardName()),
          config(cfg),
          outputFirst(! aggregate.empty() && inputCard == 1 ? cfg.numOut : 0),
          outputCount(outputFirst + (outputCard == 2 ? cfg.numOut2 : outputCard == 1 ? cfg.numOut : 0)),
          rateSlot(outputCard == 2 ? 1 : 0),
          inputBase(inputCard == 2 ? cfg.numIn : 0),
          inputCount(inputCard == 2 ? cfg.numIn2 : inputCard == 1 ? cfg.numIn : 0),
          extraInputs(! aggregate.empty() && outputCard == 1 ? cfg.numIn : 0),
          hasIn(inputCount > 0), hasOut(outputCount > 0),
          rate(ownRate()), block(cfg.blockSize),
          inputPrefix(inputCard == 2 ? "In2 " : "In ") {}

    ~OBJVirtualAudioDevice() override { stop(); }

    //--------------------------------------------------------------------------
    juce::StringArray getOutputChannelNames() override { return names("Out ", outputCount); }
    juce::StringArray getInputChannelNames() override  { return names(inputPrefix, hasIn ? inputCount + extraInputs : 0); }

    juce::Array<double> getAvailableSampleRates() override
    {
        juce::Array<double> r;
        for (double x : availableRates()) r.add(x);
        return r;
    }

    juce::Array<int> getAvailableBufferSizes() override
    {
        juce::Array<int> b;
        for (int x : availableBlocks()) b.add(x);
        return b;
    }

    int getDefaultBufferSize() override { return config.blockSize; }

    juce::String open(const juce::BigInteger& inputChannels, const juce::BigInteger& outputChannels,
                      double sampleRate, int bufferSizeSamples) override
    {
        stop();
        if (rateSlot == 1 && state().secondOutBroken) return lastError = "the virtual card refuses to open";

        activeIn = inputChannels;
        activeIn.setRange(hasIn ? inputCount : 0, 2 * kMaxInputs, false);
        activeOut = outputChannels;
        activeOut.setRange(outputCount, 256, false);
        activeOut.setRange(0, outputFirst, false);

        rate = ownRate();
        for (double r : availableRates()) if (std::fabs(r - sampleRate) < 0.5) rate = r;
        if (hasOut) state().cardRate[rateSlot] = rate;
        block = config.blockSize;
        for (int b : availableBlocks()) if (b == bufferSizeSamples) block = b;

        opened = true;
        lastError = {};
        return {};
    }

    void close() override
    {
        stop();
        opened = false;
    }

    bool isOpen() override { return opened; }

    void start(juce::AudioIODeviceCallback* cb) override
    {
        if (! opened || cb == nullptr) return;
        stop();

        callback = cb;
        cb->audioDeviceAboutToStart(this);
        runner = std::make_unique<Runner>(*this);
        runner->startThread(juce::Thread::Priority::highest);
    }

    void stop() override
    {
        std::unique_ptr<Runner> r;
        std::swap(r, runner);
        if (r != nullptr) r->stopThread(5000);          // the callback is flushed before this returns
        r.reset();

        if (auto* cb = std::exchange(callback, nullptr))
            cb->audioDeviceStopped();
    }

    bool isPlaying() override { return runner != nullptr && runner->isThreadRunning(); }

    juce::String getLastError() override { return lastError; }

    int    getCurrentBufferSizeSamples() override { return block; }
    double getCurrentSampleRate() override        { return rate; }
    int    getCurrentBitDepth() override          { return 32; }

    juce::BigInteger getActiveOutputChannels() const override { return activeOut; }
    juce::BigInteger getActiveInputChannels() const override  { return activeIn; }

    // Like JUCE's CoreAudio device: the latencies PLUS the buffer (see the latency model in the header).
    int getOutputLatencyInSamples() override { return hasOut ? config.outLatency + block : 0; }
    int getInputLatencyInSamples() override  { return hasIn ? config.inLatency + block : 0; }

private:
    //--------------------------------------------------------------------------
    static juce::StringArray names(const char* prefix, int n)
    {
        juce::StringArray a;
        for (int i = 0; i < n; ++i) a.add(juce::String(prefix) + juce::String(i + 1));
        return a;
    }

    /// The audio thread. Absolute deadlines: block k is due at start + k * bs / sr, whatever the
    /// previous block cost; if the thread falls more than 100 ms behind (a debugger, a suspended
    /// laptop) the schedule is re-anchored instead of firing a burst to catch up.
    struct Runner : public juce::Thread
    {
        explicit Runner(OBJVirtualAudioDevice& d) : juce::Thread("OBJ Virtual audio"), dev(d) {}

        void run() override { dev.audioLoop(*this); }

        OBJVirtualAudioDevice& dev;
    };

    void audioLoop(juce::Thread& self)
    {
        using clock = std::chrono::steady_clock;

        const int    bs  = block;
        const double sr  = rate;
        const int    nIn  = activeIn.countNumberOfSetBits();
        const int    nOut = activeOut.countNumberOfSetBits();

        std::vector<int> inChannels, outChannelsUnused;
        for (int c = activeIn.findNextSetBit(0); c >= 0; c = activeIn.findNextSetBit(c + 1)) inChannels.push_back(c);

        std::vector<std::vector<float>> inBuf((size_t) nIn, std::vector<float>((size_t) bs, 0.0f));
        std::vector<std::vector<float>> outBuf((size_t) std::max(1, nOut), std::vector<float>((size_t) bs, 0.0f));
        std::vector<const float*> inPtr((size_t) nIn);
        std::vector<float*> outPtr((size_t) std::max(1, nOut));
        for (int i = 0; i < nIn; ++i)  inPtr[(size_t) i] = inBuf[(size_t) i].data();
        for (int i = 0; i < nOut; ++i) outPtr[(size_t) i] = outBuf[(size_t) i].data();

        // The loopback source: the first active output channel, kept as a ring indexed by stream frame.
        const int delay = loopbackDelaySamples(config, bs);
        const int ringSize = delay + 2 * bs + 8;
        std::vector<float> ring((size_t) ringSize, 0.0f);

        std::vector<double> phase((size_t) nIn, 0.0);
        std::vector<int64_t> nextImpulse((size_t) nIn, 0);
        std::vector<int> lastKind((size_t) nIn, -1);

        const auto blockDur = std::chrono::duration<double>((double) bs / sr);
        auto anchor = clock::now();
        int64_t stream = 0;                      // frames produced since start
        int64_t blockIndex = 0;
        int64_t lastClick = -(int64_t) sr;

        while (! self.threadShouldExit())
        {
            // ---- the inputs for this block
            for (int i = 0; i < nIn; ++i)
            {
                auto& sig = state().inputs[(size_t) (inputBase + inChannels[(size_t) i])];
                const int kind = sig.kind.load(std::memory_order_relaxed);
                float* dst = inBuf[(size_t) i].data();

                if (kind != lastKind[(size_t) i])
                {
                    if (kind == (int) Signal::impulse) nextImpulse[(size_t) i] = stream;   // the first one at once
                    lastKind[(size_t) i] = kind;
                }

                if (kind == (int) Signal::sine)
                {
                    const double a = sig.amp.load(std::memory_order_relaxed);
                    const double step = sig.freq.load(std::memory_order_relaxed) / sr;
                    double p = phase[(size_t) i];
                    for (int j = 0; j < bs; ++j) {
                        dst[j] = (float) (a * std::sin(2.0 * M_PI * p));
                        p += step;
                        if (p >= 1.0) p -= std::floor(p);
                    }
                    phase[(size_t) i] = p;
                }
                else if (kind == (int) Signal::impulse)
                {
                    std::fill(dst, dst + bs, 0.0f);
                    const float a = (float) sig.amp.load(std::memory_order_relaxed);
                    const int64_t period = std::max<int64_t>(1, (int64_t) std::llround(sig.period.load(std::memory_order_relaxed) * sr));
                    int64_t& next = nextImpulse[(size_t) i];
                    while (next < stream + bs) {
                        if (next >= stream) dst[next - stream] = a;
                        next += period;
                    }
                }
                else if (kind == (int) Signal::loopback)
                {
                    for (int j = 0; j < bs; ++j) {
                        const int64_t src = stream + j - delay;
                        dst[j] = src >= 0 ? ring[(size_t) (src % ringSize)] : 0.0f;
                    }
                }
                else
                {
                    std::fill(dst, dst + bs, 0.0f);
                }
            }

            for (auto& o : outBuf) std::fill(o.begin(), o.end(), 0.0f);

            // ---- the callback
            {
                const juce::ScopedLock sl(callbackLock);
                if (callback != nullptr)
                    callback->audioDeviceIOCallbackWithContext(inPtr.data(), nIn, outPtr.data(), nOut, bs, {});
            }

            // ---- keep the output for a loopback input
            if (nOut > 0)
                for (int j = 0; j < bs; ++j)
                    ring[(size_t) ((stream + j) % ringSize)] = outBuf[0][(size_t) j];

            if (auto& st = state(); nOut > 0 && st.capturing.load(std::memory_order_acquire))
            {
                int64_t at = st.captureAt.load(std::memory_order_relaxed);
                const int left = 2 * st.capturePair.load(std::memory_order_relaxed), right = std::min(left + 1, nOut - 1);
                for (int j = 0; j < bs && 2 * at + 1 < (int64_t) st.capture.size(); ++j, ++at) {
                    st.capture[(size_t) (2 * at)]     = left < nOut ? outBuf[(size_t) left][(size_t) j] : 0.0f;
                    st.capture[(size_t) (2 * at + 1)] = left < nOut ? outBuf[(size_t) right][(size_t) j] : 0.0f;
                }
                st.captureAt.store(at, std::memory_order_release);
            }

            if (nOut > 0 && hasOut)
                for (int j = 0; j < bs; ++j)
                    if (std::fabs(outBuf[0][(size_t) j]) > 0.1f && stream + j - lastClick > (int64_t) (0.05 * sr)) {
                        lastClick = stream + j;
                        const auto heard = anchor + std::chrono::duration_cast<clock::duration>(blockDur * blockIndex
                            + std::chrono::duration<double>((double) (j + bs + config.outLatency) / sr));
                        auto& st = state();
                        const int64_t n = st.clicks.load(std::memory_order_relaxed);
                        st.clickHeard[(size_t) (n % 64)].store((int64_t) heard.time_since_epoch().count());
                        st.clicks.store(n + 1, std::memory_order_release);
                    }

            stream += bs;
            ++blockIndex;

            // ---- wait for the next deadline
            auto due = anchor + std::chrono::duration_cast<clock::duration>(blockDur * blockIndex);
            const auto now = clock::now();
            if (now > due + std::chrono::milliseconds(100)) {            // fell far behind: re-anchor
                anchor = now;
                blockIndex = 0;
                due = now;
            }
            // Sleep in short slices so a stop request is honoured within a few milliseconds.
            while (! self.threadShouldExit()) {
                const auto left = due - clock::now();
                if (left <= clock::duration::zero()) break;
                std::this_thread::sleep_for(std::min<clock::duration>(left, std::chrono::milliseconds(2)));
            }
        }
    }

    //--------------------------------------------------------------------------
    double ownRate() const
    {
        if (const double r = state().cardRate[rateSlot]; r > 0) return r;
        return rateSlot == 1 ? config.sampleRate2 : config.sampleRate;
    }

    const Config config;
    const int  outputFirst, outputCount, rateSlot;
    const int  inputBase, inputCount, extraInputs;      // which signals, and how many channels, this device's inputs are
    const bool hasIn, hasOut;
    double rate;
    int    block;
    const char* inputPrefix;
    juce::BigInteger activeIn, activeOut;
    bool   opened = false;
    juce::String lastError;

    juce::CriticalSection callbackLock;
    juce::AudioIODeviceCallback* callback = nullptr;
    std::unique_ptr<Runner> runner;
};

//==============================================================================
class OBJVirtualAudioDeviceType : public juce::AudioIODeviceType
{
public:
    explicit OBJVirtualAudioDeviceType(const Config& cfg) : juce::AudioIODeviceType(cardName()), config(cfg)
    {
        state().fireDeviceChange = [this] { callDeviceChangeListeners(); };
    }
    ~OBJVirtualAudioDeviceType() override { state().fireDeviceChange = nullptr; }

    void scanForDevices() override {}

    juce::StringArray getDeviceNames(bool wantInputNames = false) const override
    {
        juce::StringArray names;
        if (wantInputNames) {
            if (config.numIn > 0)  names.add(cardName());
            if (config.numIn2 > 0 && state().secondPresent) names.add(secondCardName());
        } else {
            if (config.numOut > 0) names.add(cardName());
            if (config.numOut2 > 0 && state().secondOutPresent) names.add(secondOutCardName());
        }
        if (! state().aggregateName.empty()) names.add(juce::String(state().aggregateName));
        return names;
    }

    int getDefaultDeviceIndex(bool) const override { return 0; }

    int getIndexOfDevice(juce::AudioIODevice* device, bool asInput) const override
    {
        if (device != nullptr && device->getName() == secondOutCardName())
            return asInput ? -1 : getDeviceNames(false).indexOf(secondOutCardName());
        if (device == nullptr || device->getName() != cardName()) return -1;
        return (asInput ? (config.numIn > 0 || config.numIn2 > 0) : config.numOut > 0) ? 0 : -1;
    }

    bool hasSeparateInputsAndOutputs() const override { return false; }

    juce::AudioIODevice* createDevice(const juce::String& outputDeviceName,
                                      const juce::String& inputDeviceName) override
    {
        const juce::String mine(cardName()), second(secondCardName()), out2(secondOutCardName());
        if (const auto& agg = state().aggregateName; ! agg.empty() && outputDeviceName == juce::String(agg)) {
            if (inputDeviceName != outputDeviceName) return nullptr;
            return new OBJVirtualAudioDevice(config, state().aggregateIn == secondCardName() ? 2 : 1,
                                             state().aggregateOut == secondOutCardName() ? 2 : 1, agg);
        }
        if (outputDeviceName.isNotEmpty() && outputDeviceName != mine && outputDeviceName != out2) return nullptr;
        if (outputDeviceName == out2 && (config.numOut2 <= 0 || !state().secondOutPresent)) return nullptr;
        if (inputDeviceName.isNotEmpty() && inputDeviceName != mine && inputDeviceName != second) return nullptr;
        if (inputDeviceName == second && !state().secondPresent) return nullptr;
        if (outputDeviceName.isEmpty() && inputDeviceName.isEmpty()) return nullptr;
        const int inputCard = inputDeviceName.isEmpty() ? 0 : inputDeviceName == second ? 2 : 1;
        return new OBJVirtualAudioDevice(config, inputCard, outputDeviceName.isEmpty() ? 0 : outputDeviceName == out2 ? 2 : 1);
    }

private:
    Config config;
};

} // namespace objvirtual
