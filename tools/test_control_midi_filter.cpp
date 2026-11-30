// The pure half of the MIDI consumption (`objekat/OBJControlMidiFilter.h`, docs/plan_midi_mapping.md 2.3 / 2.4):
// which messages a mapping takes, the note-ons let through and their note-offs (no stuck note), learning, the
// bounded queue and its single wake-up, the coalescing of CCs, the counters.
//
//     clang++ -std=c++17 -I objekat tools/test_control_midi_filter.cpp -o /tmp/tcmf && /tmp/tcmf
//
// Exit: 0 if every assertion passes, 1 otherwise.

#include "OBJControlMidiFilter.h"
#include <cstdio>
#include <string>
#include <vector>

using namespace objctl;

static int total = 0;
static std::vector<std::string> fails;

static void check(const std::string& label, bool ok)
{
    ++total;
    if (!ok) { fails.push_back(label); std::printf("  FAIL %s\n", label.c_str()); }
}

static std::shared_ptr<const Snapshot> snap(bool learning, std::vector<DeviceSources> devices)
{
    auto s = std::make_shared<Snapshot>();
    s->learning = learning;
    s->devices = std::move(devices);
    return s;
}

static DeviceSources dev(const std::string& id, std::vector<std::pair<int, int>> cc, std::vector<std::pair<int, int>> notes)
{
    DeviceSources d;
    d.id = id;
    for (auto& p : cc) d.cc.set(size_t(slotOf(p.first, p.second)));
    for (auto& p : notes) d.notes.set(size_t(slotOf(p.first, p.second)));
    return d;
}

static uint64_t clockNs = 0;
static Verdict send(FilterCore& f, const char* id, Kind k, int ch, int n, int v, bool* wake = nullptr)
{
    bool w = false;
    const Verdict r = f.decide(id, k, ch, n, v, ++clockNs, w);
    if (wake) *wake = w;
    return r;
}

int main()
{
    // ── a mapped CC is consumed, whatever its target's activity; an unmapped one passes ─────────────────────
    {
        FilterCore f;
        f.setSnapshot(snap(false, { dev("midiin_a", { { 1, 20 } }, { { 1, 60 } }) }));
        check("mapped CC consumed", send(f, "midiin_a", Kind::cc, 1, 20, 64) == Verdict::consumed);
        check("same CC, other channel passes", send(f, "midiin_a", Kind::cc, 2, 20, 64) == Verdict::passed);
        check("other CC passes", send(f, "midiin_a", Kind::cc, 1, 21, 64) == Verdict::passed);
        check("same CC, other device passes", send(f, "midiin_b", Kind::cc, 1, 20, 64) == Verdict::passed);
        check("mapped note-on consumed", send(f, "midiin_a", Kind::noteOn, 1, 60, 100) == Verdict::consumed);
        check("mapped note-off consumed (its note-on was consumed)", send(f, "midiin_a", Kind::noteOff, 1, 60, 0) == Verdict::consumed);
        check("unmapped note passes", send(f, "midiin_a", Kind::noteOn, 1, 62, 100) == Verdict::passed);
        check("other messages pass", send(f, "midiin_a", Kind::other, 0, 0, 0) == Verdict::passed);
        const Counters c = f.counters();
        check("counters: consumed 3", c.consumed == 3);
        check("counters: passed 5", c.passed == 5);
        check("queue holds the 3 consumed", f.queued() == 3);
    }

    // ── no stuck note: a note-on let through, then mapped, then its note-off ────────────────────────────────
    {
        FilterCore f;
        check("note-on 61 passes (unmapped)", send(f, "midiin_a", Kind::noteOn, 1, 61, 90) == Verdict::passed);
        f.setSnapshot(snap(false, { dev("midiin_a", {}, { { 1, 61 } }) }));
        check("its note-off passes although 61 is mapped now", send(f, "midiin_a", Kind::noteOff, 1, 61, 0) == Verdict::passed);
        check("...and was not queued", f.queued() == 0);
        check("a second note-off is the mapping's", send(f, "midiin_a", Kind::noteOff, 1, 61, 0) == Verdict::consumed);
        check("a new note-on 61 is consumed", send(f, "midiin_a", Kind::noteOn, 1, 61, 90) == Verdict::consumed);
        check("its note-off is consumed (no bit left)", send(f, "midiin_a", Kind::noteOff, 1, 61, 0) == Verdict::consumed);
    }
    {   // the same through learning, and per device / channel
        FilterCore f;
        send(f, "midiin_a", Kind::noteOn, 3, 70, 80);
        f.setSnapshot(snap(true, {}));
        check("learning: the held note's off passes", send(f, "midiin_a", Kind::noteOff, 3, 70, 0) == Verdict::passed);
        check("learning: a note-on is consumed", send(f, "midiin_a", Kind::noteOn, 3, 70, 80) == Verdict::consumed);
        send(f, "midiin_a", Kind::noteOn, 4, 70, 80);   // consumed while learning: no bit left
        f.setSnapshot(snap(false, {}));
        send(f, "midiin_a", Kind::noteOn, 5, 70, 80);   // passes, bit on channel 5
        check("a note-off on another channel is not the held one",
              send(f, "midiin_a", Kind::noteOff, 6, 70, 0) == Verdict::passed);   // unmapped: passes anyway
        check("the bit is per device", send(f, "midiin_b", Kind::noteOff, 5, 70, 0) == Verdict::passed);
    }

    // ── learning consumes everything of a device; only notes and CCs are queued ─────────────────────────────
    {
        FilterCore f;
        f.setSnapshot(snap(true, {}));
        check("learning: unmapped CC consumed", send(f, "midiin_a", Kind::cc, 1, 5, 10) == Verdict::consumed);
        check("learning: pitch bend & co consumed", send(f, "midiin_a", Kind::other, 0, 0, 0) == Verdict::consumed);
        check("learning: only the CC is queued", f.queued() == 1);
        f.setSnapshot(snap(false, {}));
        check("learning off: it passes again", send(f, "midiin_a", Kind::cc, 1, 5, 10) == Verdict::passed);
    }

    // ── malformed numbers are never ours ───────────────────────────────────────────────────────────────────
    {
        FilterCore f;
        f.setSnapshot(snap(true, {}));
        check("channel 0 passes", send(f, "midiin_a", Kind::cc, 0, 5, 10) == Verdict::passed);
        check("channel 17 passes", send(f, "midiin_a", Kind::noteOn, 17, 5, 10) == Verdict::passed);
        check("number 128 passes", send(f, "midiin_a", Kind::cc, 1, 128, 10) == Verdict::passed);
    }

    // ── the queue: one wake-up, bounded, dropped counted ────────────────────────────────────────────────────
    {
        FilterCore f;
        f.setSnapshot(snap(false, { dev("midiin_a", { { 1, 20 } }, {}) }));
        bool wake = false;
        send(f, "midiin_a", Kind::cc, 1, 20, 1, &wake);
        check("first event asks for a drain", wake);
        send(f, "midiin_a", Kind::cc, 1, 20, 2, &wake);
        check("second does not", !wake);
        auto& got = f.takePending();
        check("drain returns both, oldest first", got.size() == 2 && got[0].value == 1 && got[1].value == 2);
        check("event carries device, channel, number",
              got[0].device && got[0].device->id == "midiin_a" && got[0].channel == 1 && got[0].number == 20);
        check("time stamps grow", got[0].timeNs < got[1].timeNs);
        f.releasePending();
        send(f, "midiin_a", Kind::cc, 1, 20, 3, &wake);
        check("after the drain the next event asks again", wake);
        f.releasePending(); f.takePending(); f.releasePending();

        for (size_t i = 0; i < FilterCore::kCapacity + 10; ++i) send(f, "midiin_a", Kind::cc, 1, 20, int(i % 100));
        const Counters c = f.counters();
        check("queue is bounded", f.queued() == FilterCore::kCapacity);
        check("the overflow is counted", c.dropped == 10);
        check("an overflowing message is consumed all the same", send(f, "midiin_a", Kind::cc, 1, 20, 5) == Verdict::consumed);
        check("every consumed message is counted, dropped or not", f.counters().consumed == 3 + FilterCore::kCapacity + 10 + 1);
    }

    // ── coalescing ──────────────────────────────────────────────────────────────────────────────────────────
    {
        FilterCore f;
        f.setSnapshot(snap(false, { dev("midiin_a", { { 1, 20 }, { 1, 21 } }, { { 1, 60 } }) }));
        for (int v : { 10, 20, 30 }) send(f, "midiin_a", Kind::cc, 1, 20, v);
        send(f, "midiin_a", Kind::cc, 1, 21, 40);
        send(f, "midiin_a", Kind::noteOn, 1, 60, 100);
        send(f, "midiin_a", Kind::cc, 1, 20, 50);
        auto& ev = f.takePending();
        const size_t removed = f.coalesce(ev);
        check("coalesce removes the superseded CCs (3 of CC 20)", removed == 3);
        check("left: CC21, the note, the last CC20", ev.size() == 3);
        check("order kept", ev[0].number == 21 && ev[1].kind == Kind::noteOn && ev[2].number == 20 && ev[2].value == 50);
        f.releasePending();
    }
    {   // 0 and 127 are buttons: never coalesced away
        FilterCore f;
        f.setSnapshot(snap(false, { dev("midiin_a", { { 2, 20 } }, {}) }));
        send(f, "midiin_a", Kind::cc, 2, 20, 127);
        send(f, "midiin_a", Kind::cc, 2, 20, 0);
        send(f, "midiin_a", Kind::cc, 2, 20, 127);
        send(f, "midiin_a", Kind::cc, 2, 20, 0);
        auto& ev = f.takePending();
        check("a button's 127 / 0 run is kept whole", f.coalesce(ev) == 0 && ev.size() == 4);
        f.releasePending();
        send(f, "midiin_a", Kind::cc, 2, 20, 127);
        send(f, "midiin_a", Kind::cc, 2, 20, 64);
        send(f, "midiin_a", Kind::cc, 2, 20, 0);
        auto& ev2 = f.takePending();
        check("a fader stroke between them goes", f.coalesce(ev2) == 1 && ev2.size() == 2 && ev2[0].value == 127 && ev2[1].value == 0);
        f.releasePending();
    }
    {   // sources are told apart: device, channel, controller
        FilterCore f;
        f.setSnapshot(snap(false, { dev("midiin_a", { { 1, 20 }, { 2, 20 } }, {}), dev("midiin_b", { { 1, 20 } }, {}) }));
        send(f, "midiin_a", Kind::cc, 1, 20, 10);
        send(f, "midiin_a", Kind::cc, 2, 20, 11);
        send(f, "midiin_b", Kind::cc, 1, 20, 12);
        send(f, "midiin_a", Kind::cc, 1, 20, 13);
        auto& ev = f.takePending();
        check("only the same source is coalesced", f.coalesce(ev) == 1 && ev.size() == 3);
        f.releasePending();
    }

    // ── ignored devices and the counters ────────────────────────────────────────────────────────────────────
    {
        FilterCore f;
        f.noteIgnored(); f.noteIgnored();
        check("ignored are counted apart", f.counters().ignored == 2 && f.counters().consumed == 0 && f.counters().passed == 0);
        f.noteDelivered(5);
        check("delivered", f.counters().delivered == 5);
        f.resetCounters();
        check("reset", f.counters().ignored == 0 && f.counters().delivered == 0);
    }

    // ── a snapshot swap never loses the queue ───────────────────────────────────────────────────────────────
    {
        FilterCore f;
        f.setSnapshot(snap(false, { dev("midiin_a", { { 1, 20 } }, {}) }));
        send(f, "midiin_a", Kind::cc, 1, 20, 10);
        f.setSnapshot(snap(false, {}));
        check("events queued before the swap stay queued", f.queued() == 1);
        check("and the source passes now", send(f, "midiin_a", Kind::cc, 1, 20, 10) == Verdict::passed);
    }

    std::printf("%d assertions, %zu failed\n", total, fails.size());
    return fails.empty() ? 0 : 1;
}
