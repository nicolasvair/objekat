// OBJControlMidiFilter.h — what decides, for each incoming MIDI message, « mine or the instruments' »
// (docs/plan_midi_mapping.md, 2.3 / 2.4, increment 2).
//
// PURE C++17 — no JUCE, no Tracktion, no Foundation — so that its rules can be compiled and asserted alone
// (tools/test_control_midi_filter.cpp). The engine's side is a thin adapter in OBJEngineCore.mm: it derives
// tracktion's `MidiInputMessageFilter` (engine patch 0052), turns a `juce::MidiMessage` into the plain numbers
// below and calls `decide`.
//
// ═══ The rules ═══
//
//  - A MAPPED source is CONSUMED, whether or not its target is « active » now: the filter knows sources, never
//    the activity (that is decided later, on the main thread). A consumed message reaches no instrument, no
//    recording, no « All MIDI Ins ».
//  - While the mapping LEARNS, EVERYTHING that comes from a device is consumed — notes, CCs and every other
//    message (pitch bend, program change, sysex...) — but only notes and CCs are queued (the others have no
//    ControlEvent).
//  - THE DEVICES THIS NEVER LOOKS AT are the adapter's to name (« All MIDI Ins », a mirror, never a source; the
//    computer keyboard, which has its own road): they are counted as `ignored` and pass.
//  - NO STUCK NOTES. A note-on that was LET THROUGH leaves a bit behind (per device, channel and note); the
//    matching note-off passes too — and is not routed — even if a mapping took the note meanwhile, or the mapping
//    started to learn. Without it the instrument would keep a note whose release a mapping ate. Cost: one bit.
//    The reverse (a note-on consumed, a note-off that arrives after the mapping is gone) passes: an instrument
//    ignores a release it never heard the press of.
//  - The snapshot (which sources are mapped, whether learning) is IMMUTABLE and swapped as a whole from the main
//    thread; the message thread only copies a shared pointer under a spin lock a few instructions long. Nothing
//    here allocates once a device has been seen (a device's state is made the first time one of its messages
//    arrives, and by `prepareDevice` from the main thread when the list changes).
//  - THE QUEUE is bounded (4096): an event that finds it full is lost and COUNTED (`dropped`) — the message
//    itself is consumed all the same. The first event into an empty queue asks the caller to schedule a drain
//    (`needWake`), and only that one until the drain has run. At the drain, CCs are coalesced: of a run of CCs
//    from one source, only the last is kept — except values 0 and 127, which are never dropped (a button sends
//    them, and a press that coalesced away is a press lost).
//  - Counters are relaxed atomics: `consumed`, `passed`, `ignored`, `dropped`, `coalesced`, `delivered`.
#pragma once

#include <algorithm>
#include <array>
#include <atomic>
#include <bitset>
#include <cstdint>
#include <memory>
#include <string>
#include <string_view>
#include <unordered_set>
#include <vector>

namespace objctl {

/// A spin lock for sections of a few instructions. Not the audio thread's business, so spinning is acceptable.
class SpinLock {
public:
    void lock() noexcept { while (held.exchange(true, std::memory_order_acquire)) {} }
    void unlock() noexcept { held.store(false, std::memory_order_release); }
private:
    std::atomic<bool> held { false };
};
struct SpinGuard {
    explicit SpinGuard(SpinLock& l) noexcept : lock(l) { lock.lock(); }
    ~SpinGuard() { lock.unlock(); }
    SpinLock& lock;
};

enum class Kind : uint8_t { cc, noteOn, noteOff, other };
enum class Verdict : uint8_t { passed, consumed };

constexpr int kSlots = 16 * 128;                      // channel (1…16) × controller or note (0…127)
inline int slotOf(int channel, int number) { return (channel - 1) * 128 + number; }
inline bool validSlot(int channel, int number) { return channel >= 1 && channel <= 16 && number >= 0 && number <= 127; }

/// Which sources of one device are mapped. Immutable once built.
struct DeviceSources {
    std::string id;
    std::bitset<kSlots> cc;
    std::bitset<kSlots> notes;
};

/// What the main thread tells the message thread: which sources are mapped, and whether everything is consumed.
struct Snapshot {
    bool learning = false;
    std::vector<DeviceSources> devices;
};

/// What the message thread remembers of a device between two snapshots: the note-ons it let through.
class DeviceState {
public:
    DeviceState(std::string deviceID, int idx) : id(std::move(deviceID)), index(idx) {}
    const std::string id;
    const int index;                                  // stable, in order of first sight

    void markPassed(int slot) noexcept { bits[size_t(slot) >> 6].fetch_or(uint64_t(1) << (slot & 63), std::memory_order_relaxed); }
    /// True (and forgets) when the note-on of that slot was let through.
    bool takePassed(int slot) noexcept {
        const uint64_t mask = uint64_t(1) << (slot & 63);
        return (bits[size_t(slot) >> 6].fetch_and(~mask, std::memory_order_relaxed) & mask) != 0;
    }
    bool isPassed(int slot) const noexcept { return (bits[size_t(slot) >> 6].load(std::memory_order_relaxed) >> (slot & 63)) & 1; }
    int passedCount() const noexcept {
        int n = 0;
        for (auto& w : bits) n += __builtin_popcountll(w.load(std::memory_order_relaxed));
        return n;
    }
private:
    std::array<std::atomic<uint64_t>, kSlots / 64> bits {};
};

/// One consumed message, as queued.
struct Event {
    const DeviceState* device = nullptr;
    Kind kind = Kind::cc;
    uint8_t channel = 1;                              // 1…16
    uint8_t number = 0;                               // controller or note
    uint8_t value = 0;                                // CC value, or note-on velocity; 0 for a note-off
    uint64_t timeNs = 0;                              // monotonic, taken on the message thread
};

struct Counters {
    uint64_t consumed = 0, passed = 0, ignored = 0, dropped = 0, coalesced = 0, delivered = 0;
};

class FilterCore {
public:
    static constexpr size_t kCapacity = 4096;

    FilterCore() {
        pending.reserve(kCapacity);
        spare.reserve(kCapacity);
        snapshot = std::make_shared<const Snapshot>();
    }

    // ── main thread ────────────────────────────────────────────────────────────────────────────────

    void setSnapshot(std::shared_ptr<const Snapshot> s) {
        SpinGuard g(snapshotLock);
        snapshot = std::move(s);
    }
    std::shared_ptr<const Snapshot> currentSnapshot() const {
        SpinGuard g(const_cast<SpinLock&>(snapshotLock));
        return snapshot;
    }

    /// Makes a device's state ahead of its first message, so that the message thread never has to.
    void prepareDevice(std::string_view id) { (void) state(id); }

    /// Takes what is queued (oldest first). The vector stays valid until `releasePending`; main thread only.
    std::vector<Event>& takePending() {
        SpinGuard g(queueLock);
        std::swap(pending, spare);
        wakePending = false;
        return spare;
    }
    void releasePending() { spare.clear(); }

    /// Of a run of CCs from one source, only the last survives — except values 0 and 127, never dropped.
    /// Returns how many were removed. Pure, order-preserving.
    size_t coalesce(std::vector<Event>& events) {
        if (events.size() < 2) return 0;
        struct Key { const DeviceState* d; uint8_t ch, n; bool operator==(const Key& o) const { return d == o.d && ch == o.ch && n == o.n; } };
        struct Hash { size_t operator()(const Key& k) const { return std::hash<const void*>()(k.d) ^ (size_t(k.ch) << 20) ^ (size_t(k.n) << 8); } };
        std::unordered_set<Key, Hash> later;                        // sources that have a LATER event of their own
        std::vector<char> keep(events.size(), 1);
        for (size_t i = events.size(); i-- > 0; ) {
            const Event& e = events[i];
            if (e.kind != Kind::cc) continue;
            const Key k { e.device, e.channel, e.number };
            if (later.count(k) && e.value != 0 && e.value != 127) keep[i] = 0;
            later.insert(k);
        }
        size_t removed = 0, w = 0;
        for (size_t i = 0; i < events.size(); ++i) {
            if (keep[i]) events[w++] = events[i]; else ++removed;
        }
        events.resize(w);
        coalescedCount.fetch_add(removed, std::memory_order_relaxed);
        return removed;
    }

    void noteDelivered(size_t n) { deliveredCount.fetch_add(n, std::memory_order_relaxed); }

    size_t queued() const {
        SpinGuard g(const_cast<SpinLock&>(queueLock));
        return pending.size();
    }

    Counters counters() const {
        return { consumedCount.load(std::memory_order_relaxed), passedCount.load(std::memory_order_relaxed),
                 ignoredCount.load(std::memory_order_relaxed), droppedCount.load(std::memory_order_relaxed),
                 coalescedCount.load(std::memory_order_relaxed), deliveredCount.load(std::memory_order_relaxed) };
    }
    void resetCounters() {
        consumedCount = 0; passedCount = 0; ignoredCount = 0; droppedCount = 0; coalescedCount = 0; deliveredCount = 0;
    }

    /// The devices seen so far (for the status). Main thread.
    std::vector<std::pair<std::string, int>> devicesSeen() const {
        SpinGuard g(const_cast<SpinLock&>(registryLock));
        std::vector<std::pair<std::string, int>> out;
        for (auto& d : states) out.emplace_back(d->id, d->passedCount());
        return out;
    }

    // ── message thread ─────────────────────────────────────────────────────────────────────────────

    void noteIgnored() noexcept { ignoredCount.fetch_add(1, std::memory_order_relaxed); }

    /// The decision for ONE message. `channel` 1…16 and `number` 0…127 matter for cc / noteOn / noteOff only;
    /// `value` is the CC value or the note-on velocity. `needWake` is set when the caller must schedule a drain.
    Verdict decide(std::string_view deviceID, Kind kind, int channel, int number, int value, uint64_t timeNs,
                   bool& needWake) {
        needWake = false;
        const std::shared_ptr<const Snapshot> snap = currentSnapshot();
        const bool learning = snap->learning;
        const DeviceSources* sources = nullptr;
        for (auto& d : snap->devices) if (d.id == deviceID) { sources = &d; break; }

        const bool slotOk = kind != Kind::other && validSlot(channel, number);
        if (kind != Kind::other && !slotOk) return pass();             // malformed: never ours
        const int slot = slotOk ? slotOf(channel, number) : 0;

        switch (kind) {
        case Kind::other:
            return learning ? consume(nullptr, kind, 0, 0, 0, timeNs, needWake, /*queue*/ false) : pass();
        case Kind::cc: {
            const bool mapped = learning || (sources && sources->cc.test(size_t(slot)));
            return mapped ? consume(&state(deviceID), kind, channel, number, value, timeNs, needWake, true) : pass();
        }
        case Kind::noteOn: {
            const bool mapped = learning || (sources && sources->notes.test(size_t(slot)));
            if (mapped) return consume(&state(deviceID), kind, channel, number, value, timeNs, needWake, true);
            state(deviceID).markPassed(slot);
            return pass();
        }
        case Kind::noteOff: {
            DeviceState& st = state(deviceID);
            if (st.takePassed(slot)) return pass();                     // its note-on went through: so does it
            const bool mapped = learning || (sources && sources->notes.test(size_t(slot)));
            return mapped ? consume(&st, kind, channel, number, 0, timeNs, needWake, true) : pass();
        }
        }
        return pass();
    }

private:
    Verdict pass() noexcept { passedCount.fetch_add(1, std::memory_order_relaxed); return Verdict::passed; }

    Verdict consume(const DeviceState* dev, Kind kind, int channel, int number, int value, uint64_t timeNs,
                    bool& needWake, bool queue) {
        consumedCount.fetch_add(1, std::memory_order_relaxed);
        if (!queue) return Verdict::consumed;
        Event e;
        e.device = dev; e.kind = kind; e.channel = uint8_t(channel); e.number = uint8_t(number);
        e.value = uint8_t(std::clamp(value, 0, 127)); e.timeNs = timeNs;
        SpinGuard g(queueLock);
        if (pending.size() >= kCapacity) {
            droppedCount.fetch_add(1, std::memory_order_relaxed);
        } else {
            pending.push_back(e);                                       // reserved: no allocation
            if (!wakePending) { wakePending = true; needWake = true; }
        }
        return Verdict::consumed;
    }

    DeviceState& state(std::string_view id) {
        SpinGuard g(registryLock);
        for (auto& d : states) if (d->id == id) return *d;
        states.push_back(std::make_unique<DeviceState>(std::string(id), int(states.size())));   // once per device
        return *states.back();
    }

    SpinLock snapshotLock;
    std::shared_ptr<const Snapshot> snapshot;

    SpinLock queueLock;
    std::vector<Event> pending, spare;
    bool wakePending = false;

    SpinLock registryLock;
    std::vector<std::unique_ptr<DeviceState>> states;                   // never erased: pointers in events stay valid

    std::atomic<uint64_t> consumedCount { 0 }, passedCount { 0 }, ignoredCount { 0 },
                          droppedCount { 0 }, coalescedCount { 0 }, deliveredCount { 0 };
};

} // namespace objctl
