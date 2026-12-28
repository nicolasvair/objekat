//
//  OBJCardHelpers.h
//
//  What both engines need of a sound card and of a MIDI input, with no engine in it (JUCE and CoreAudio only): the
//  private aggregate as everyone else must see it, the meter of the inputs, the watch of the Bluetooth switch, the
//  activity of a MIDI input, the gate of the control mapping. Included by OBJEngineCore.mm (Tracktion) and
//  RustEngine/OBJRustEngine.mm. The methods are in OBJCards.h and OBJMidiShared.h, their variables in OBJCardIvars.h.
//

#pragma once
#include <juce_audio_devices/juce_audio_devices.h>
#include <array>
#include <atomic>
#include <functional>
#include <mutex>
#include <string>
#include <vector>
#include "OBJControlMidiFilter.h"
#include "OBJVirtualAudioDevice.h"
#include "Shared/OBJAggregateDevice.h"
#include "Shared/OBJCoreAudioProbe.h"
#include "Shared/OBJInputCardPolicy.h"
#include "Shared/OBJSampleRatePolicy.h"

// The private AGGREGATE the engine holds while the inputs are taken from a card other than the output
// card (@see Shared/OBJAggregateDevice.h). From JUCE's side it is ONE CoreAudio device with both sides,
// named `objaggregate::makeName`; from everyone else's it does not exist: its name never reaches a
// list, an answer, the window or Settings.xml, and what is shown and kept is the REAL output card.
// A function-local static behind a mutex: the property storage reads it from whatever thread saves.
struct OBJAggState {
    std::mutex  mutex;
    bool        live = false;      // an aggregate is the open device
    std::string name;              // the aggregate's own name (kept after it is gone: a late save may still carry it)
    std::string outputName;        // the REAL output card's name: what the user chose, what Settings.xml keeps
    std::string outputUID, inputUID;
    int         inputCount = 0;    // the input window's width (N): the engine sees the card's inputs and no others
};
// `inline`, never `static`: both engines include this file, and `OBJInputMeter`, of which the linker keeps one copy, must read
// the state the running engine writes.
inline OBJAggState& objAgg() { static OBJAggState s; return s; }

namespace objcard {
/// What an aggregate asks of the system's cards, or of the virtual ones: one road for both, so that a test with no card goes
/// the way a real one goes.
struct System {
    bool isVirtual = false;
    bool describe(const std::string& uid, objaggregate::Card& c) const { return isVirtual ? objvirtual::describe(uid, c) : objaggregate::describe(uid, c); }
    std::vector<double> availableRates(const std::string& uid) const { return isVirtual ? objvirtual::ratesOf(uid) : objaggregate::availableRates(uid); }
    double nominalRate(const std::string& uid) const { return isVirtual ? objvirtual::rateOf(uid) : objaggregate::nominalRate(uid); }
    bool setNominalRate(const std::string& uid, double rate) const { return isVirtual ? objvirtual::setRate(uid, rate) : objaggregate::setNominalRate(uid, rate); }
    objaggregate::Live create(const objaggregate::Card& out, const objaggregate::Card& in, int serial, std::string& error, int waitMs) const {
        return isVirtual ? objvirtual::createAggregate(out, in, serial, error) : objaggregate::create(out, in, serial, error, waitMs);
    }
    /// Is this card a group made by the system or by the user (AirPlay, multi-output, aggregate)? One cannot hold another.
    bool isGroup(const std::string& uid) const { return isVirtual ? objvirtual::isGroup(uid) : objaggregate::isGroup(uid); }
    void destroy(objaggregate::Live& h) const { if (isVirtual) objvirtual::destroyAggregate(h); else objaggregate::destroy(h); }
};
} // namespace objcard

inline bool objIsAggregateName(const juce::String& n) { return objaggregate::isOurs(n.toStdString()); }

/// Stands before JUCE on the list of cards. JUCE, seeing the open card gone, takes another at once and plays on it. Three cards
/// are closed here first, so that it finds nothing open and takes none:
///  - the card LOCKED to the project (M-AUD-08), which is waited for;
///  - the card HELD: a headset's speaker leaves the list for a moment when its microphone opens or closes. It is not gone, and
///    must not cost the user their output (@see -outputCardIsAway);
///  - our own aggregate, whose real output card is taken again.
struct OBJLockedCardGuard : public juce::AudioIODeviceType::Listener {
    juce::AudioDeviceManager* cards = nullptr;
    juce::AudioIODeviceType*  type = nullptr;
    juce::String              name;               // empty = no lock: JUCE's own behaviour (M-AUD-04)
    juce::String              held;               // empty = no card is held
    bool                      away = false;       // the held card, or the aggregate, has been closed here
    juce::AudioDeviceManager::AudioDeviceSetup setup;    // what was open then
    std::function<void()>     onAway;
    void audioDeviceListChanged() override {
        auto* dev = cards != nullptr ? cards->getCurrentAudioDevice() : nullptr;
        if (dev == nullptr) return;
        const juce::String open = dev->getName();
        const bool ours = objIsAggregateName(open);
        if ((!ours && open != name && open != held) || type->getDeviceNames(false).contains(open)) return;
        if (ours || open == held) { away = true; setup = cards->getAudioDeviceSetup(); }
        cards->closeAudioDevice();
        if (away && onAway) onAway();
    }
};

/// The output card's name as the USER knows it: the setup's own, unless the setup names our aggregate.
static juce::String objRealOutputName(const juce::AudioDeviceManager::AudioDeviceSetup& setup) {
    if (!objIsAggregateName(setup.outputDeviceName)) return setup.outputDeviceName;
    std::lock_guard<std::mutex> lock(objAgg().mutex);
    return juce::String(objAgg().outputName);
}

/// How many input channels the engine sees on a device: all of them, except on the aggregate, where
/// the input card's own window (the output card's inputs sit after it and are never addressed).
inline int objInputWindowCount(juce::AudioIODevice& d) {
    const int n = d.getInputChannelNames().size();
    if (!objIsAggregateName(d.getName())) return n;
    std::lock_guard<std::mutex> lock(objAgg().mutex);
    return std::min(n, objAgg().inputCount);
}

/// The name of the card a device stands for: its own, unless it is our aggregate (then the real output card).
static juce::String objRealDeviceName(juce::AudioIODevice& d) {
    juce::String n = d.getName();
    if (!objIsAggregateName(n)) return n;
    std::lock_guard<std::mutex> lock(objAgg().mutex);
    return juce::String(objAgg().outputName);
}

// The internal name of the computer keyboard's virtual MIDI input: a CONSTANT, never shown as it is (the
// interface localises it from `computerKeyboard` in -midiInputDevices). Tracktion derives the device id from it
// (`vmidiin_<hash>`), so it is also stable from one launch, and one machine, to the next.
static const juce::String kOBJComputerKeyboardMidiName ("Computer Keyboard");

/// Ce qui, dans le device ouvert, change le workgroup que les workers doivent rejoindre : la carte,
/// sa fréquence, son buffer. Vide = rien d'ouvert.
static juce::String objAudioBindingSignature(juce::AudioDeviceManager& jdm) {
    auto* dev = jdm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return {};
    // The aggregate is named by the process and a serial: a signature carrying that name would change at
    // every rebuild, and stop a recording for nothing. It carries what the aggregate is MADE of instead.
    juce::String name = dev->getName();
    if (objIsAggregateName(name)) {
        std::lock_guard<std::mutex> lock(objAgg().mutex);
        name = juce::String("aggregate[in=") + objAgg().inputUID + ",out=" + objAgg().outputUID + "]";
    }
    return dev->getTypeName() + "|" + name + "|" + juce::String(dev->getCurrentSampleRate())
         + "|" + juce::String(dev->getCurrentBufferSizeSamples());
}

/// What a recording depends on in the open card: the binding signature (type, name, rate, buffer) AND the
/// active input / output channels. Empty = nothing open. @see -stopRecordingIfCardChanged.
static juce::String objRecordCardSignature(juce::AudioDeviceManager& jdm) {
    auto* dev = jdm.getCurrentAudioDevice();
    if (dev == nullptr || !dev->isOpen()) return {};
    return objAudioBindingSignature(jdm)
         + "|in=" + dev->getActiveInputChannels().toString(16)
         + "|out=" + dev->getActiveOutputChannels().toString(16);
}

// Peak meter on the card's INPUTS (recording work, increment 1): a second juce::AudioIODeviceCallback
// beside Tracktion's DeviceManager, registered only while the inputs are open. It reads the device's
// own input buffers — what the card delivers, before any gain or routing — and keeps, per DEVICE
// channel, the linear peak since the last read (the reader clears it: -audioInputPeaksDb).
//
// Two JUCE facts it is built around:
//  - the input buffers are COMPACTED to the active channels, so `map` turns "i-th active channel"
//    back into the device's channel number (a card with inputs 1, 3, 4 open hands over 3 buffers);
//  - every callback after the first is given an UNCLEARED scratch buffer as its output, and
//    AudioDeviceManager ADDS that buffer to the real output: a meter that left it alone would put
//    garbage into the speakers. It clears its outputs every block.
struct OBJInputMeter : public juce::AudioIODeviceCallback {
    static constexpr int kMax = 64;
    std::array<std::atomic<float>, kMax> peak;
    // A SEPARATE accumulator for the picture of a take being recorded (L11): reading it clears only itself, so it never
    // steals the peaks the Inputs tab's meters read from `peak`.
    std::array<std::atomic<float>, kMax> recPeak;
    std::array<int, kMax>                map {};
    std::atomic<int>                     numActive { 0 };
    std::atomic<int>                     numDeviceChannels { 0 };

    OBJInputMeter() { for (auto& p : peak) p.store(0.0f); for (auto& p : recPeak) p.store(0.0f); }

    void audioDeviceAboutToStart(juce::AudioIODevice* d) override {
        int n = 0;
        const auto act = d->getActiveInputChannels();
        for (int c = act.findNextSetBit(0); c >= 0 && n < kMax; c = act.findNextSetBit(c + 1))
            if (c < kMax) map[(size_t) n++] = c;
        numActive.store(n);
        numDeviceChannels.store(std::min(kMax, objInputWindowCount(*d)));
        for (auto& p : peak) p.store(0.0f);
        for (auto& p : recPeak) p.store(0.0f);
    }

    void audioDeviceStopped() override {}

    void audioDeviceIOCallbackWithContext(const float* const* in, int nIn, float* const* out, int nOut,
                                          int numSamples, const juce::AudioIODeviceCallbackContext&) override {
        for (int c = 0; c < nOut; ++c)
            if (out[c] != nullptr) juce::FloatVectorOperations::clear(out[c], numSamples);
        const int n = std::min(nIn, numActive.load(std::memory_order_relaxed));
        for (int i = 0; i < n; ++i) {
            if (in[i] == nullptr) continue;
            const auto r = juce::FloatVectorOperations::findMinAndMax(in[i], numSamples);
            const float m = std::max(std::abs(r.getStart()), std::abs(r.getEnd()));
            auto& p = peak[(size_t) map[(size_t) i]];
            if (m > p.load(std::memory_order_relaxed)) p.store(m, std::memory_order_relaxed);
            auto& rp = recPeak[(size_t) map[(size_t) i]];
            if (m > rp.load(std::memory_order_relaxed)) rp.store(m, std::memory_order_relaxed);
        }
    }
};

// A note event kept for the red block of a recording in progress (L11, docs/plan_retours_2026-11-04.md).
struct OBJLiveMidiEvent {
    uint8_t pitch    = 0;
    uint8_t velocity = 0;
    bool    on       = false;
    double  ms       = 0.0;      // juce::Time::getMillisecondCounterHiRes() when it arrived
};

// The loudest note-on velocity on a MIDI input since the last read.
//
// While a recording is under way (`capturing`) it also keeps the note events, for the picture of the take being
// made — a fixed ring of 1024, emptied by `drain` on the main thread. The listener runs on whatever thread delivered
// the message (CoreMIDI's, the main thread for the computer keyboard, several for "All MIDI Ins"): it never blocks —
// the lock is only TRIED, and an event that finds it busy or the ring full is dropped (a picture, not the recording,
// which Tracktion makes by its own road). Nothing is allocated here.
struct OBJMidiActivityCore {
    static constexpr size_t kLiveRing = 1024;

    std::atomic<int> peak { 0 };
    std::atomic<bool> capturing { false };
    juce::SpinLock lock;                                  // guards `ring` and `ringCount`
    std::array<OBJLiveMidiEvent, kLiveRing> ring {};
    size_t ringCount = 0;

    void push(int pitch, int velocity, bool on) {
        if (!capturing.load(std::memory_order_relaxed)) return;
        const juce::SpinLock::ScopedTryLockType guard(lock);
        if (!guard.isLocked() || ringCount >= kLiveRing) return;
        ring[ringCount++] = { (uint8_t) juce::jlimit(0, 127, pitch), (uint8_t) juce::jlimit(0, 127, velocity), on,
                              juce::Time::getMillisecondCounterHiRes() };
    }

    // Main thread: the events since the last drain, oldest first.
    void drain(std::vector<OBJLiveMidiEvent>& out) {
        const juce::SpinLock::ScopedLockType guard(lock);
        out.assign(ring.begin(), ring.begin() + (std::ptrdiff_t) ringCount);
        ringCount = 0;
    }

    // Main thread: starts (or stops) keeping events; either way the ring starts empty.
    void setCapturing(bool on) {
        {
            const juce::SpinLock::ScopedLockType guard(lock);
            ringCount = 0;
        }
        capturing.store(on, std::memory_order_relaxed);
    }

    /// Any thread that delivers the device's messages.
    void noteOn(int note, int velocity) {
        const int v = std::max(1, velocity);
        int cur = peak.load();
        while (v > cur && !peak.compare_exchange_weak(cur, v)) {}
        push(note, v, true);
    }
    void noteOff(int note, int velocity) { push(note, velocity, false); }
};

// The engine's door for the control mapping (patch 0052 under Tracktion): `consume` is called on the thread that delivers
// each MIDI message (CoreMIDI's, the injecting thread of the virtual device), before anything else sees it. All the
// rules live in objctl::FilterCore; this only turns a juce message into plain numbers, leaves out the two devices that
// are never a source ("All MIDI Ins", a mirror; the computer keyboard, which has its own road), and asks the main
// thread for a drain when the queue goes from empty to not. It never blocks and, once a device has been seen, never
// allocates — apart from the block of that one `dispatch_async`.
struct OBJControlMidiGate {
    objctl::FilterCore core;
    std::function<void()> wake;          // any thread: the queue goes from empty to not

    static uint64_t nowNs() { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }   // ProcessInfo.systemUptime's clock

    /// True when a mapping owns this message: nobody else may see it.
    bool consume(const juce::String& deviceID, const juce::String& deviceName, const juce::MidiMessage& m) noexcept {
        if (deviceID == "all_midi_in" || deviceName == kOBJComputerKeyboardMidiName) { core.noteIgnored(); return false; }
        objctl::Kind kind = objctl::Kind::other;
        int number = 0, value = 0;
        if (m.isController())      { kind = objctl::Kind::cc;      number = m.getControllerNumber(); value = m.getControllerValue(); }
        else if (m.isNoteOn())     { kind = objctl::Kind::noteOn;  number = m.getNoteNumber();       value = m.getVelocity(); }
        else if (m.isNoteOff())    { kind = objctl::Kind::noteOff; number = m.getNoteNumber(); }   // includes a note-on of velocity 0
        bool needWake = false;
        const auto verdict = core.decide(std::string_view(deviceID.toRawUTF8(), deviceID.getNumBytesAsUTF8()), kind,
                                         m.getChannel(), number, value, nowNs(), needWake);
        if (needWake && wake) wake();
        return verdict == objctl::Verdict::consumed;
    }
};

/// What the Bluetooth state machine listens to while it waits for the system to calm down: the audio device
/// manager's own change broadcasts (the device list, the open device) and CoreAudio's own properties —
/// the device list, and the rate and channel layout of the cards involved. Main thread, both ways.
struct OBJInputCardWatch : public juce::ChangeListener {
    juce::AudioDeviceManager&  dm;
    std::function<void()>      onChange;
    struct Registered { AudioObjectID object; AudioObjectPropertyAddress address; AudioObjectPropertyListenerBlock block; };
    std::vector<Registered>    registered;

    OBJInputCardWatch(juce::AudioDeviceManager& manager, const std::vector<AudioObjectID>& devices, std::function<void()> fn)
        : dm(manager), onChange(std::move(fn))
    {
        dm.addChangeListener(this);
        add(kAudioObjectSystemObject, { kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain });
        for (AudioObjectID d : devices) {
            if (d == kAudioObjectUnknown) continue;
            add(d, { kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain });
            add(d, { kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain });
            add(d, { kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain });
        }
    }
    ~OBJInputCardWatch() override
    {
        dm.removeChangeListener(this);
        for (auto& r : registered) {
            AudioObjectRemovePropertyListenerBlock(r.object, &r.address, dispatch_get_main_queue(), r.block);
            Block_release(r.block);          // this file is MRC: the block was copied to the heap by `add`
        }
    }
    void add(AudioObjectID object, AudioObjectPropertyAddress address)
    {
        std::function<void()>* fn = &onChange;
        AudioObjectPropertyListenerBlock block = Block_copy(^(UInt32, const AudioObjectPropertyAddress*) { if (*fn) (*fn)(); });
        if (AudioObjectAddPropertyListenerBlock(object, &address, dispatch_get_main_queue(), block) == noErr)
            registered.push_back({ object, address, block });
        else
            Block_release(block);
    }
    void changeListenerCallback(juce::ChangeBroadcaster*) override { if (onChange) onChange(); }
};
