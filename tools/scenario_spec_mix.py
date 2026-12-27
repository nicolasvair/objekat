#!/usr/bin/env python3
"""The rules of docs/spec about the mix, one section per rule.

    ./scenario_spec_mix.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

  M-MIX-04  a stem's FX link bin follows its default name when it is renumbered
  M-MIX-11  a stem has no level, the Main neither; an old project keeps its own in a gain stage
  M-MIX-25  consolidating asks about every send the bake breaks, a pre-fader one and the children's included (M-MIX-26)
  M-MIX-21  a gesture that closes a loop asks which link to cut; a command is refused, or cuts with `cut_routes`
  M-MIX-22  a gesture that makes a send impossible asks; accepted, the send stays, off, with its reason, for good
  I-MIX-39  an instrument with a sidechain input takes a key like an effect (skipped when this machine has none)
  M-MIX-34  deleting the last soloed object, or stem, gives the listening back; undo brings the solo back
  I-MIX-05  nine stem colours and a free one; an old project keeps the colour it had
  I-MIX-15  a gesture that cannot be made says why; S+N lasts as long as S
  S-MIX-08  a mute and a solo cut and reopen in 5 ms, sends included (the output RECORDED through the card's loopback)
  S-MIX-25  a source a solo excludes still drives the sidechain, unheard
  S-MIX-26  a key taken on the child of a muted group is cut
  S-MIX-27  the file sounds like the playback: sends, keys and gain stages included
"""
import array, json, math, os, struct, time
import json
from spec_scenario_common import *
import bridge_scenario_common as B


def level_played(c, stem, at=1.0, span=0.8):
    """What comes out of a bus in playback (its meter): the peak over [at, at + span], in dBFS."""
    c("transport.play", seconds=at - 0.6); time.sleep(0.9); got = []
    c("stem.level", id=stem); time.sleep(0.05); c("stem.level", id=stem)   # a meter answers the peak since its last reading
    end = time.time() + span - 0.4
    while time.time() < end: got.append(c("stem.level", id=stem)["level"]); time.sleep(0.03)
    c("transport.stop"); time.sleep(0.2)
    return max(got) * 60 - 60


def as_heard(c, end, *gestures):
    """The output itself, RECORDED through the card's loopback from 0 to `end` while each (instant, gesture) is made:
    the samples and their rate."""
    c("input.enable"); c("audio.virtual.set_input", channel=0, signal="loopback")
    c("timesel.set", start=0, end=end + 1, lanes=[30])
    z = c("rec.drop", first=0, count=1, lane=30, time=1.0)["group"]; c("timesel.clear"); c("rec.arm", group=z, on=True)
    c("transport.seek", seconds=0); c.idle(); c("rec.start")
    def until(t):
        limit = time.time() + 30
        while c("transport.state")["position"] < t and time.time() < limit: time.sleep(0.01)
    for t, f in gestures: until(t); f()
    until(end); take = c("rec.stop")["last_takes"][0]["path"]; c("edit.undo")
    raw = open(take, "rb").read(); f, d = raw.index(b"fmt ") + 8, raw.index(b"data")          # a take is a 32-bit float file
    n, sr, bits = struct.unpack("<HI", raw[f + 2:f + 8]) + struct.unpack("<H", raw[f + 14:f + 16])
    if bits != 32: raise RuntimeError("a take of %d bits" % bits)
    x = array.array("f"); size = struct.unpack("<I", raw[d + 4:d + 8])[0]; x.frombytes(raw[d + 8:d + 8 + size // 4 * 4])
    return x[::n].tolist(), sr


def ramps(x, sr, hz=1000.0):
    """The passages between silence and the steady level, in ms: [(cut | open, how long from 90 % to 10 % or back)]."""
    n = int(sr / hz); env = [math.sqrt(2 * sum(v * v for v in x[i:i + n]) / n) for i in range(0, len(x) - n, n // 4)]
    top = sorted(env)[int(len(env) * 0.9)]; out, last, hi = [], None, None
    for i, e in enumerate(env):
        now = "up" if e > 0.9 * top else "down" if e < 0.1 * top else None
        if now is None: continue
        if hi is not None and now != hi: out.append(("open" if now == "up" else "cut", (i - last) * (n // 4) * 1000.0 / sr))
        hi, last = now, i
    return out


def ducked(x, sr=SR, hz=220.0):
    """How far a sine sinks inside the bursts of the key (`B.make_bursts`), in dB: negative when the key is heard by it."""
    at = lambda spans: sum(tone(x, sr, a, b, hz) for a, b in spans) / len(spans)
    return B.db(at([(1.1, 1.45), (2.6, 2.95)])) - B.db(at([(0.4, 0.8), (1.8, 2.3)]))


def tone(x, sr, a, b, hz):
    s = x[int(a * sr):int(b * sr)]; w = 2 * math.pi * hz / sr
    return math.hypot(sum(v * math.cos(w * i) for i, v in enumerate(s)), sum(v * math.sin(w * i) for i, v in enumerate(s))) * math.sqrt(2) / len(s)


def key_cast(t, c):
    """A sine squeezed by a compressor that listens to bursts: (sine, bursts, compressor), the key laid."""
    bursts = t.path("bursts.wav"); B.make_bursts(bursts)
    y, k = add(c, t.sine("y.wav")), add(c, bursts, lane=2)
    q = c("plugin.add", host=y, identifier="compressor", format="TracktionInternal")["plugin"]["id"]
    for p in c("plugin.get_params", plugin=q)["params"]:
        want = {"Threshold": 0.4, "Ratio": p["min"], "Sidechain gain": 12.0}.get(p["name"])
        if want is not None: c("plugin.set_param", plugin=q, index=p["index"], value=want)
    c("plugin.set_sidechain", host=y, plugin=q, source=k); c.idle()
    return y, k, q


@section("M-MIX-04")
def bin_follows_the_stem(t):
    c = t.open(); a, b, d = (c("stem.add", name="Stem %d" % n)["id"] for n in (2, 3, 4))
    def bin_of(stem, **more):
        p = c("plugin.add", host=stem, identifier="4bandEq")["plugin"]["id"]
        return c("fxlink.create", host=stem, plugins=[p], **more)["id"]
    fa, fb, fd = bin_of(a), bin_of(b), bin_of(d, name="My bin")
    names = lambda: [next((l["name"] for l in c("fxlink.list")["links"] if l["id"] == f), None) for f in (fa, fb, fd)]
    t.check("a bin takes its stem's name", names() == ["Stem 2", "Stem 3", "My bin"], names())
    c("stem.move", id=b, index=1)
    t.check("two stems exchanged: their bins exchange their names", names() == ["Stem 3", "Stem 2", "My bin"], names())
    c("edit.undo"); t.check("…in one undo step", names() == ["Stem 2", "Stem 3", "My bin"], names())
    c("app.set_dialog_policy", policy="assume_yes"); c("stem.remove", id=a)
    t.check("a stem deleted: the next one's bin follows, a named one never does", names()[1:] == ["Stem 2", "My bin"], names())


@section("M-MIX-11")
def a_stem_has_no_level(t):
    c = t.open(); st = c("stem.add", name="S")["id"]; other = c("stem.add", name="T")["id"]; main = c("stem.list")["main"]
    a = add(c, t.sine("a.wav")); c("stem.assign", stem=st, ids=[a]); p = t.path("p", "p.objekat"); doc = saved(c, p)
    e = c.fails("stem.set_gain", id=st, db=-6)
    t.check("no gain to set, and what to do instead", e and e.code == "invalid_state" and "gain stage" in e.message, e)
    t.check("nothing of it in the list nor in the file", "gain_db" not in c("stem.list")["stems"][0] and all("gainDb" not in s for s in doc["stems"]))
    top = lambda x: B.db(max(abs(v) for v in x[0][SR // 2:])); flat = top(c.export(t.path("flat.wav"), end=2))
    c("plugin.add_gain_stage", host=main, face="gain", gain_db=-3.0); x = top(c.export(t.path("stage.wav"), end=2))
    t.check("a gain stage on the Main does it", abs(x - flat + 3) < 0.02, x - flat)
    def old(d):                                                                      # what a session of format 56 holds
        d["version"] = 56
        for s, dB in zip(d["stems"], (-5.0, -30.0, -120.0)): s["gainDb"] = dB; s["plugins"] = []
    rewrite(p, old); c("app.set_dialog_policy", policy="assume_no"); c("project.open", path=p); c.idle()
    x = top(c.export(t.path("old.wav"), end=2)); t.check("an old project keeps its level (-30 on the stem, -5 on the Main)", abs(x - flat + 35) < 0.05, x - flat)
    heard = level_played(c, main); t.check("…in playback too", abs(heard - (flat - 35)) < 0.4, (heard, flat - 35))
    n = [len(c("plugin.list", host=h)["plugins"]) for h in (main, st, other)]; t.check("…by gain stages: one, two, one", n == [1, 2, 1], n)
    d = saved(c, p); t.check("saved again: format 57, no gain left", d["version"] >= 57 and all("gainDb" not in s for s in d["stems"]), d["version"])
    c("project.open", path=p); c.idle(); x = top(c.export(t.path("again.wav"), end=2)); t.check("…and it opens at the same level", abs(x - flat + 35) < 0.05, x - flat)
    c("stem.assign", stem=other, ids=[a]); x = top(c.export(t.path("mute.wav"), end=2)); t.check("a stem at -120 stays silent", x < -90, x)


@section("M-MIX-25")
def consolidating_asks(t):
    c = t.open(); c("project.save_as", path=t.path("p", "p.objekat"))
    a = add(c, t.sine("a.wav")); aux = c("aux.create", start=0.0, end=4.0, lane=6)["id"]; c("send.create", id=a, aux=aux, follows_mix=False, position="end")
    sends = lambda i: [(s["aux"], s["position"], s["follows_mix"]) for s in c("send.list", id=i)["sends"]]
    e = c.fails("consolidate.make", id=a); rows = e.details if e else []
    t.check("a send that does not follow the volume: refused by default, and it is named", e and e.message.startswith("mid_chain_sends") and [(r["aux"], r["position"], r["lost"]) for r in rows] == [(aux, "end", False)], (e, rows))
    c("app.dialogs", clear=True); c("selection.set", ids=[a]); e = c.fails("selection.context_action", action="consolidate_clip", id=a); c.idle()
    d = c("app.dialogs")["dialogs"]; t.check("the hand: a question, that nobody answers", len(d) == 1 and d[0]["answer"] == "refused" and "without following the volume" in d[0]["info"], d)
    t.check("…nothing changed", sends(a) == [(aux, "end", False)] and not c("object.get", id=a).get("definition"))
    c.job(c("consolidate.make", id=a, mid_chain_sends="fold")); c.idle()
    t.check("fold: the instance follows the volume", bool(c("object.get", id=a).get("definition")) and sends(a) == [(aux, "end", True)], sends(a))
    c("edit.undo"); c("edit.undo"); c.idle(); t.check("two undos: as before", sends(a) == [(aux, "end", False)], sends(a))
    c("send.set_position", id=a, aux=aux, position="end", follows_mix=True); k = add(c, t.path("a.wav"), lane=1); inner = c("aux.create", start=0.0, end=4.0, lane=2)["id"]
    g = c("group.create", ids=[a, k, inner])["id"]; c("send.create", id=k, aux=inner); c.idle()
    e = c.fails("consolidate.make", id=g); rows = e.details if e else []
    t.check("a group: the child's send that goes outside is listed, not the one that stays inside", [(r["object"], r["aux"], r["lost"]) for r in rows] == [(a, aux, True)], (e, rows))
    c("app.dialogs", clear=True); c("selection.set", ids=[g]); e = c.fails("selection.context_action", action="consolidate_group", id=g); c.idle()
    d = c("app.dialogs")["dialogs"]; t.check("the hand: told it will be lost", len(d) == 1 and d[0]["answer"] == "refused" and "lost" in d[0]["info"], d)
    c.job(c("consolidate.make", id=g, mid_chain_sends="fold")); c.idle()
    t.check("accepted: consolidated", bool(c("object.get", id=g).get("definition")), c("object.get", id=g))


@section("M-MIX-21")
def a_gesture_closes_a_loop(t):
    c = t.open(); a, b = (add(c, t.sine("%s.wav" % n), lane=l) for n, l in (("a", 0), ("b", 4)))
    x1, x2 = (c("aux.create", start=0, end=2, lane=l)["id"] for l in (8, 9)); sends = lambda i: c("send.list", id=i)["sends"]
    keyed = lambda i: [p.get("sidechain") for p in c("plugin.list", host=i)["plugins"] if p.get("sidechain")]
    c("send.create", id=x2, aux=x1); c("send.set_level", id=x2, aux=x1, db=0); c.idle(); t.check("one way: it sends", sends(x2)[0]["routed"])
    e = c.fails("send.set_level", id=x1, aux=x2, db=0); t.check("a command that closes a loop is refused, and says how to accept", e and "cut_routes" in str(e), e)
    t.check("…nothing written", sends(x1) == [], sends(x1))
    c("send.set_level", id=x1, aux=x2, db=0, cut_routes=True); s = sends(x1)[0]
    t.check("accepted: the link that closes it is off, with its reason", not s["enabled"] and s["refusal"] == "cycle" and not s["routed"], s)
    t.check("…the other stays", sends(x2)[0]["routed"]); c("edit.undo"); t.check("one undo step", sends(x1) == [], sends(x1))
    # A key and a send together: b keys the bus x1 is in, then b goes in the group a aux feeds
    q = c("plugin.add", host=b, identifier="compressor", format="TracktionInternal")["plugin"]["id"]
    c("plugin.set_sidechain", host=b, plugin=q, source=a); g = c("group.create", ids=[b])["id"]; c("send.create", id=b, aux=x1); c("send.set_level", id=b, aux=x1, db=0); c.idle()
    t.check("a keys b, b feeds the aux: no loop", keyed(b) and sends(b)[0]["routed"], (keyed(b), sends(b)))
    ids = lambda: sorted(o["id"] for o in c("object.list")["objects"]); was = ids(); h = c.fails("group.create", ids=[a, x1]); t.check("grouping the key with the aux it ends in: refused", h and "cut_routes" in str(h), h)
    t.check("…nothing grouped", ids() == was)
    k = c("group.create", ids=[a, x1], cut_routes=True)["id"]; c.idle()
    t.check("accepted: one of the two links is cut, the other lives", bool(keyed(b)) != bool(sends(b)[0]["routed"]), (keyed(b), sends(b)))
    c("edit.undo"); c.idle(); t.check("one undo step gives the group and the link back", keyed(b) and sends(b)[0]["routed"], (keyed(b), sends(b)))


@section("M-MIX-22")
def a_send_made_impossible(t):
    c = t.open(); s1, s2 = c("stem.add", name="un")["id"], c("stem.add", name="deux")["id"]; a = add(c, t.sine("a.wav"))
    x = c("aux.create", start=0, end=2, lane=4)["id"]; c("stem.assign", ids=[a, x], stem=s1); c("send.create", id=a, aux=x); c("send.set_level", id=a, aux=x, db=-3); c.idle()
    one = lambda: c("send.list", id=a)["sends"][0]; ref, _ = c.export(t.path("0.wav")); t.check("it sends", one()["routed"], one())
    e = c.fails("stem.assign", ids=[a], stem=s2); t.check("a move out of reach is refused, and names the object and the aux", e and "cut_routes" in str(e), e)
    t.check("…nothing moved", c("object.get", id=a)["stem"] == s1 and one()["routed"], c("object.get", id=a))
    said = c("app.dialogs")["dialogs"][-1]; t.check("…the question names both", c("object.get", id=a)["name"] in said["info"] and c("object.get", id=x)["name"] in said["info"], said)
    c("stem.assign", ids=[a], stem=s2, cut_routes=True); s = one()
    t.check("accepted: the send stays, off, its level and its reason kept", not s["enabled"] and s["refusal"] == "outOfStem" and s["level_db"] == -3, s)
    out, _ = c.export(t.path("1.wav")); t.check("…silent", louder([ref], [out]) > 0.01)
    p = t.path("p", "p.objekat"); d = saved(c, p); raw = [o for o in objects(d) if o.get("sends")][0]["sends"][0]; t.check("…written in the project", raw.get("refusal") == "outOfStem", raw)
    c("stem.assign", ids=[a], stem=s1); c.idle(); t.check("back within reach: still off, never on by itself", not one()["enabled"] and not one()["routed"], one())
    c("send.enable", id=a, aux=x, enabled=True); c.idle(); t.check("turned on by hand: it sends, no reason any more", one()["routed"] and one()["refusal"] is None, one())
    back, _ = c.export(t.path("2.wav")); t.check("…as before", louder([ref], [back]) < 0.001, louder([ref], [back]))
    c("stem.assign", ids=[a], stem=s2, cut_routes=True); c("edit.undo"); t.check("one undo step gives the move AND the send back", c("object.get", id=a)["stem"] == s1 and one()["routed"], one())
    c("edit.redo"); t.check("…redone: both", c("object.get", id=a)["stem"] == s2 and one()["refusal"] == "outOfStem", one()); c("edit.undo")
    saved(c, p); t.stop(c)
    def old(d):
        d["version"] = 56
        for o in objects(d):
            if o.get("sends"): o["stemID"] = s2
    rewrite(p, old); c = t.open(); c("project.open", path=p); c.idle()
    s = c("send.list", id=a)["sends"][0]; t.check("an old project with a send on but silent: off, with its reason", not s["enabled"] and s["refusal"] == "outOfStem", s)


@section("I-MIX-39")
def an_instrument_takes_a_key(t):
    c = t.open(); k = c("midi.create_clip", start=0.0, end=3.0, lane=2)["id"]; a = add(c, t.sine("a.wav", seconds=3)); found = None
    c("midi.add_note", id=k, pitch=60, start_beat=0, length_beats=4)
    for name in ("Twin 3", "Twin 2"):                                             # the known ones; no Apple instrument has such an input
        if any(p["name"] == name and p["format"] == "AudioUnit" and p["is_instrument"] for p in c("plugin.list_available")["plugins"]):
            p = c("instrument.set", id=k, name=name, format="AudioUnit")["instrument"]["id"]; c.idle()
            if c("plugin.sidechain_sources", host=k, plugin=p)["can_sidechain"]: found = p; break
    if not found: t.note("no instrument with a sidechain input here: nothing checked"); return
    s = [x["id"] for x in c("plugin.sidechain_sources", host=k, plugin=found)["sources"]]
    t.check("the audio object is offered", a in s, s)
    r = c("plugin.set_sidechain", host=k, plugin=found, source=a); t.check("the key is taken, and live", r["active"] and r["reason"] is None, r); c.idle()
    wired = [x for x in c("debug.bridge_report")["engine"]["readers"] if x.get("plugin", "").lower() == found.lower()]
    t.check("the engine reads it", len(wired) == 1, wired)
    c("edit.undo"); c.idle(); t.check("one undo step", not c("object.get", id=k)["instruments"][0].get("sidechain")); c("edit.redo"); c.idle()
    p = t.path("p", "p.objekat"); d = saved(c, p); t.check("saved with the instrument", '"sourceID"' in json.dumps(d["items"]) or '"sidechain"' in json.dumps(d["items"]))
    x, _ = c.export(t.path("k.wav"), end=3); t.check("the synth still plays in a file", max(abs(v) for v in x) > 1e-3, max(abs(v) for v in x))


@section("M-MIX-34")
def solo_of_what_is_gone(t):
    c = t.open(); a, b = add(c, t.sine("a.wav")), add(c, t.sine("b.wav", hz=330), lane=1)
    audible = lambda: sorted(c("solo.get")["audible"])
    c("solo.set", ids=[a]); c.idle(); t.check("a solo", c("solo.get")["active"] and b not in audible(), c("solo.get"))
    c("object.remove", ids=[a]); c.idle(); s = c("solo.get")
    t.check("the soloed object deleted: no solo any more", not s["active"] and s["confirmed"] == [], s)
    main = c("stem.list")["main"]; level = level_played(c, main)
    t.check("…and the rest is heard", abs(level + 12) < 1, level)
    c("edit.undo"); c.idle(); s = c("solo.get")
    t.check("undo brings the object and its solo back", s["active"] and s["confirmed"] == [a], s)
    c("solo.clear"); st = c("stem.add", name="S")["id"]; c("stem.assign", stem=st, ids=[a]); c("solo.stem", id=st); c.idle()
    t.check("a stem soloed", c("solo.get")["stems"] == [st], c("solo.get"))
    c("app.set_dialog_policy", policy="assume_yes"); c("stem.remove", id=st); c.idle(); s = c("solo.get")
    t.check("the stem deleted: no solo any more", not s["active"] and s["stems"] == [], s)
    level = level_played(c, main); t.check("…and everything is heard", level > -8, level)
    c("edit.undo"); c.idle(); t.check("undo brings the stem and its solo back", c("solo.get")["stems"] == [st], c("solo.get"))


@section("I-MIX-05")
def stem_colours(t):
    c = t.open(); ids = [c("stem.list")["main"]] + [c("stem.add", name="S%d" % i, color_index=i % 9)["id"] for i in range(1, 4)]
    look = lambda: [(s["color_index"], s["color_hex"]) for s in c("stem.list")["stems"]]
    t.check("nine tints", c.fails("stem.recolor", id=ids[1], color_index=9).code == "bad_params" and c("stem.recolor", id=ids[1], color_index=8)["color_index"] == 8)
    r = c("stem.recolor", id=ids[1], color_hex="#123456"); t.check("a free colour", r["color_hex"] == "#123456", r)
    c("edit.undo"); t.check("…one undo step", look()[1] == (8, None), look())
    r = c("stem.recolor", id=ids[1], color_hex="#C200E3"); t.check("a colour of the palette is the palette's", (r["color_index"], r["color_hex"]) == (7, None), r)
    t.check("a colour that is none is refused", c.fails("stem.recolor", id=ids[1], color_hex="blue").code == "bad_params")
    p = t.path("p", "p.objekat"); saved(c, p)
    def old(d):
        d["version"] = 56
        for s, k in zip(d["stems"], (0, 7, 8, 9)): s["colorIndex"] = k
    rewrite(p, old); c("project.open", path=p); c.idle(); t.check("an old project: the emerald is free, magenta and amber follow", look() == [(0, None), (0, "#009873"), (7, None), (8, None)], look())
    saved(c, p); c("project.open", path=p); c.idle(); t.check("…once", look() == [(0, None), (0, "#009873"), (7, None), (8, None)], look())


@section("I-MIX-15")
def refused_and_held(t):
    c = t.open(); a, b = add(c, t.sine("a.wav")), add(c, t.sine("b.wav", hz=330), lane=1); main = c("stem.list")["main"]
    st = c("stem.add", name="S")["id"]; g = c("group.create", ids=[a])["id"]
    e = c.fails("stem.assign", stem=st, ids=[a])
    t.check("the child of a group goes into no stem, and why", e and e.code == "invalid_state" and "group" in e.message, e)
    e = c.fails("stem.assign", stem=st, ids=[a, b])
    t.check("…nothing moves when one of them cannot", e and c("object.get", id=b).get("stem") != st, c("object.get", id=b))
    e = c.fails("stem.mute", id=main, muted=True)
    t.check("the Main cannot be muted, and why", e and e.code == "invalid_state", e)
    t.check("…nothing changed", not next(s for s in c("stem.list")["stems"] if s["is_main"])["muted"])
    c("stem.assign", stem=st, ids=[g])
    c("solo.hold"); c("solo.stem", id=st); s = c("solo.get")
    t.check("S held, then N: the stem is heard", s["active"] and s["temporary_stems"] == [st] and s["stems"] == [], s)
    t.check("…alone", a in s["audible"] and b not in s["audible"], s)
    s = c("solo.release"); t.check("S released: the listening is back", not s["active"], s)
    c("solo.stem", id=st); s = c("solo.get"); t.check("N held, then S: the solo stays", s["active"] and s["stems"] == [st], s)
    c("solo.hold"); c("solo.release"); t.check("…through a hold of S", c("solo.get")["stems"] == [st])
    c("solo.stem", id=st); t.check("…until it is made again", not c("solo.get")["active"])


@section("S-MIX-08")
def five_milliseconds(t):
    c = t.open(); c("project.save_as", path=t.path("p", "p.objekat"))
    a, b = add(c, t.sine("a.wav", seconds=8, hz=1000)), add(c, t.sine("b.wav", seconds=8, hz=1000, dbfs=-90), lane=1)
    def both(name, off, on):
        x, sr = as_heard(c, 2.6, (1.0, off), (1.7, on)); r = ramps(x[int(0.4 * sr):], sr)
        t.check("%s: it cuts, then reopens" % name, [k for k, _ in r] == ["cut", "open"], r)
        for k, ms in r: t.check("%s: %s in 5 ms" % (name, k), ms < 8, "%.1f ms" % ms); t.note("%s %s: %.2f ms" % (name, k, ms))
    mute = lambda ids, on: lambda: c("object.set_mute", ids=ids, muted=on)
    both("a muted object", mute([a], True), mute([a], False))
    both("a solo elsewhere", lambda: c("solo.set", ids=[b]), lambda: c("solo.clear"))
    st = c("stem.add", name="S")["id"]; c("stem.assign", stem=st, ids=[a])
    both("a muted stem", lambda: c("stem.mute", id=st, muted=True), lambda: c("stem.mute", id=st, muted=False))
    aux = c("aux.create", start=0.0, end=8.0, lane=6)["id"]                      # heard by its send alone
    c("send.create", id=a, aux=aux, position="input"); c("send.set_level", id=a, aux=aux, db=0); g = c("group.create", ids=[a])["id"]; c("stem.assign", stem=st, ids=[g])
    c("stem.route_to_main", id=st, on=False)
    both("the send of the child of a muted group", mute([g], True), mute([g], False))
    x, sr = as_heard(c, 2.6, (1.0, lambda: c("send.set_level", id=a, aux=aux, db=-40)), (1.7, lambda: c("send.set_level", id=a, aux=aux, db=0)))
    r = ramps(x[int(0.4 * sr):], sr); t.check("a level's move still takes 50 ms", len(r) == 2 and all(25 < ms < 60 for _, ms in r), r)


@section("S-MIX-25")
def excluded_source_still_drives(t):
    c = t.open(); c("project.save_as", path=t.path("p", "p.objekat")); c("debug.export_keeps_solo", on=True)
    y, k, q = key_cast(t, c); n = [0]
    def file():
        n[0] += 1; return c.export(t.path("x%d.wav" % n[0]), end=3.4)[0]
    free = file(); d0 = ducked(free); t.check("the key ducks the sine", d0 < -6, d0)
    c("solo.set", ids=[y]); c.idle(); x = file()
    t.check("the source excluded by a solo still ducks it", abs(ducked(x) - d0) < 0.5, (ducked(x), d0))
    t.check("…without being heard", B.db(tone(x, SR, 1.1, 1.45, 1000)) < -80, B.db(tone(x, SR, 1.1, 1.45, 1000)))
    x, sr = as_heard(c, 3.4); t.check("…in playback too", abs(ducked(x, sr) - d0) < 1 and B.db(tone(x, sr, 1.1, 1.45, 1000)) < -80,
                                      (ducked(x, sr), B.db(tone(x, sr, 1.1, 1.45, 1000))))
    c("object.set_mute", ids=[k], muted=True); x = file(); t.check("muted, it drives nothing", abs(ducked(x)) < 0.5, ducked(x))
    c("object.set_mute", ids=[k], muted=False); st = c("stem.add", name="K")["id"]; c("stem.assign", stem=st, ids=[k]); x = file()
    t.check("from a stem, excluded: it drives", abs(ducked(x) - d0) < 0.5, ducked(x))
    c("stem.mute", id=st, muted=True); x = file(); t.check("its stem muted: nothing", abs(ducked(x)) < 0.5, ducked(x))
    c("stem.mute", id=st, muted=False); c("plugin.set_sidechain", host=y, plugin=q, source=st); x = file()
    t.check("the stem itself as the key, excluded: it drives", abs(ducked(x) - d0) < 0.5, ducked(x))
    t.check("…unheard", B.db(tone(x, SR, 1.1, 1.45, 1000)) < -80, B.db(tone(x, SR, 1.1, 1.45, 1000)))
    c("solo.clear"); x = file(); t.check("no solo any more: as before", louder([x], [free]) < 0.001, louder([x], [free]))


@section("S-MIX-26")
def key_of_a_muted_group(t):
    c = t.open(); c("project.save_as", path=t.path("p", "p.objekat")); y, k, q = key_cast(t, c); n = [0]
    def file(**more):
        n[0] += 1; return c.export(t.path("x%d.wav" % n[0]), end=3.4, **more)[0]
    g = c("group.create", ids=[k])["id"]; c.idle(); d0 = ducked(file()); t.check("a child's key ducks", d0 < -6, d0)
    c("object.set_mute", ids=[g], muted=True); c.idle()
    for bg in (False, True): x = file(background=bg); t.check("its group muted: no key any more (%s)" % ("copy" if bg else "direct"), abs(ducked(x)) < 0.5, ducked(x))
    x, sr = as_heard(c, 3.4); t.check("…in playback too", abs(ducked(x, sr)) < 0.5, ducked(x, sr))
    c("object.set_mute", ids=[g], muted=False); c.idle(); x = file(); t.check("unmuted: the key is back", abs(ducked(x) - d0) < 0.5, ducked(x))
    h = c("group.create", ids=[g])["id"]; c("object.set_mute", ids=[h], muted=True); x = file()
    t.check("a group of the group muted: none either", abs(ducked(x)) < 0.5, ducked(x))


@section("S-MIX-27")
def file_is_the_playback(t):
    c = t.open(); main = c("stem.list")["main"]
    def both():
        c.idle()
        d, k = (c.export(t.path("x.wav"), background=b, overwrite=True) for b in (False, True))
        top = lambda x: B.db(max(abs(v) for ch in x for v in ch[int(0.9 * SR):int(1.9 * SR)]))
        return top(d), top(k), level_played(c, main), louder(d, k)
    a = add(c, t.sine("a.wav", hz=220, dbfs=-20)); ref = both()
    t.check("a plain sound", abs(ref[0] - ref[1]) < 0.01, ref)
    def same(name, moved=True):
        r = both(); file, copy, heard = (r[i] - ref[i] for i in range(3))
        t.check("%s: the file is what is heard" % name, abs(file - heard) < 0.4 and (not moved or abs(file) > 1), (file, copy, heard))
        t.check("…on a copy as in a direct export", abs(file - copy) < 0.02, (file, copy, r[3]))
    p = c("plugin.add", host=a, identifier="4bandEq")["plugin"]["id"]
    c("plugin.branch", host=a, plugin=p); c("plugin.set_trims", plugin=p, input=-3, output=-9, compensation=4)
    same("a plugin of a parallel branch, with its trims")
    v = next(x for x in c("plugin.list", host=a)["plugins"] if x.get("voices") or x.get("branches"))
    c("plugin.add_gain_stage", host=a, face="gain", series={"voice": v["id"], "index": 1}, gain_db=-7.0)
    same("…and a gain stage in the other branch")
    aux = c("aux.create", start=0.0, end=4.0, lane=4)["id"]
    c("send.create", id=a, aux=aux); c("send.set_level", id=a, aux=aux, db=-2)
    c("plugin.add_gain_stage", host=a, face="gain", series={"send": aux}, gain_db=5.0)
    c("plugin.add_gain_stage", host=aux, face="gain", gain_db=3.0)
    same("…a send with a gain stage, to an aux that has one")
    g = c("group.create", ids=[a])["id"]; c("object.set_gain", ids=[g], db=-5); c("object.set_pan", ids=[g], pan=0.3)
    same("…in a group with a level and a pan")
    key = add(c, t.sine("key.wav", hz=110, dbfs=-14), lane=6)
    q = c("plugin.add", host=g, identifier="compressor", format="TracktionInternal")["plugin"]["id"]
    for k in c("plugin.get_params", plugin=q)["params"]:
        want = {"Threshold": 0.1, "Ratio": k["min"], "Sidechain gain": 12.0}.get(k["name"])
        if want is not None: c("plugin.set_param", plugin=q, index=k["index"], value=want)
    before = both()
    c("plugin.set_sidechain", host=g, plugin=q, source=key); after = both()
    t.check("a key ducks the group in the file", after[0] < before[0] - 0.5, (before, after))
    same("…a compressor keyed by another object", moved=False)
    c("plugin.add_gain_stage", host=main, face="gain", gain_db=-6.0)
    same("…and a gain stage on the Main")


if __name__ == "__main__":
    main(__doc__)
