#!/usr/bin/env python3
"""The rules of docs/spec that keep work from being lost, one section per rule.

    ./scenario_spec_lost_work.py --app=/path/to/objekat.app [--jobs=3] [SECTION ...]

  M-PLG-12  a plugin absent from the machine keeps its place, its state, its curve; back, it sounds as before
  M-PRJ-08 / M-PRJ-09  a file too old is refused with a clear message; a newer one is never overwritten
  M-PRJ-18  sends whose target is not in a paste between projects are dropped and SAID
  I-PRJ-03  cancelling the load of a tab gives back the tab that was there
  M-GRP-25  detaching an instance whose speed changed needs a yes
  M-GRP-26  an object that begins before 0 consolidates whole, and still plays once moved
  I-GRP-11  leaving a consolidated edit that changed needs a yes
  M-AUD-07  the card's settings are locked during a recording
  I-MID-15  every refusal to record says why
  M-APP-10  a question becomes a parameter: without it the command refuses and changes nothing
"""
import json, os, shutil, threading, time
from spec_scenario_common import *
import bridge_scenario_common as B

EPS = 2e-6


def settled(x): return [ch[480:] for ch in x]   # a filter's first samples hold what it played before


@section("M-PLG-12")
def absent_plugin(t):
    c = t.open(); src = t.sine()
    a = add(c, src); b = add(c, src, lane=2)
    ident, fmt = APPLE_AU
    r = c("plugin.add", host=a, identifier=ident, format=fmt)
    pid = c("plugin.list", host=a)["plugins"][0]["id"]
    params = c("plugin.get_params", plugin=pid)["params"]
    c("plugin.set_param", plugin=pid, index=params[0]["index"], value=0.35)
    curve = [{"t": 0.0, "v": 0.2}, {"t": 3.0, "v": 0.9}]
    c("automation.set_points", id=a, param="plugin:%s:%s" % (pid, params[0]["param_id"]), points=curve)
    c("fxlink.create", host=a, plugins=[pid], name="Bin")
    c.idle()
    whole = c.export(t.path("whole.wav"))
    good = t.path("proj", "s.objekat"); first = saved(c, good)
    text = open(good).read()
    t.check("the fixture names the Audio Unit", ident in text)
    gone = t.path("gone", "s.objekat"); shutil.copytree(os.path.dirname(good), os.path.dirname(gone), dirs_exist_ok=True)
    # Every way the engine knows it by: its identifier, its number, its name.
    swap = [(ident, "aufx,zzzz,fake"), ("6c757767", "6c757768"), ("AULowpass", "Gone EQ")]
    def rename(path, pairs):
        text = open(path).read()
        for x, y in pairs: text = text.replace(x, y)
        open(path, "w").write(text)
    rename(gone, swap)

    c("project.open", path=gone); c.idle()
    for _ in range(20):   # one engine finds out when it opens the plugin, a moment later
        lst = c("plugin.list", host=a)["plugins"]
        if '"absent"' in json.dumps(lst): break
        time.sleep(0.25)
    flat = json.dumps(lst)
    t.check("the block is still in the chain", "aufx,zzzz,fake" in flat, flat)
    t.check("…and says it is absent", '"absent": true' in flat, flat)
    c.export(t.path("without.wav"))
    again = t.path("gone", "s2.objekat"); d2 = saved(c, again)
    d1 = json.load(open(gone))
    def chain(d): return json.dumps([d.get("fxLinks"), [o.get("plugins") for o in objects(d)]], sort_keys=True)
    t.check("saved again, the chain is what was read", chain(d1) == chain(d2), (chain(d1)[:300], chain(d2)[:300]))

    rename(again, [(y, x) for x, y in swap])
    c("project.open", path=again); c.idle()
    t.check("installed again, it is no longer absent", '"absent": true' not in json.dumps(c("plugin.list", host=a)))
    back = c.export(t.path("back.wav"))
    t.check("…and the project sounds as before", louder(settled(whole), settled(back)) < 1e-3,
            louder(settled(whole), settled(back)))


@section("M-PRJ-08")
def newer_format(t):
    c = t.open(); add(c, t.sine()); p = t.path("n", "s.objekat"); saved(c, p)
    rewrite(p, lambda d: d.__setitem__("version", d["version"] + 1))
    before = open(p).read()
    c("project.open", path=p)
    t.check("the load status names the newer format", c("project.load_status").get("newer_format"), c("project.load_status").get("newer_format"))
    t.check("saying it is reported", any("newer" in (x["title"] + x["info"]).lower() for x in c("app.dialogs")["dialogs"]), c("app.dialogs"))
    c("object.set_gain", ids=[c("object.list")["objects"][0]["id"]], db=-3)
    e = c.fails("project.save")
    t.check("saving over it is refused", e and "format" in str(e), e)
    t.check("the file did not move", open(p).read() == before)
    other = t.path("n2", "s.objekat"); c("project.save_as", path=other)
    t.check("saving elsewhere is allowed", os.path.exists(other))
    t.check("…and from then on saving works", c.fails("project.save") is None)


@section("M-PRJ-09")
def too_old(t):
    c = t.open(); add(c, t.sine()); p = t.path("o", "s.objekat"); saved(c, p)
    for v, ok in ((24, False), (3, False), (25, True)):
        rewrite(p, lambda d: d.__setitem__("version", v))
        before = open(p).read(); e = c.fails("project.open", path=p, repair_plugin_ids=False)
        t.check("format %d is %s" % (v, "opened" if ok else "refused"), (e is None) == ok, e)
        if not ok:
            t.check("…with a reason that names the format", "format" in str(e), e)
            t.check("…and the project in front is untouched", len(c("object.list")["objects"]) == 1)
        t.check("…the file is not written", open(p).read() == before)


@section("M-PRJ-18")
def paste_drops_sends(t):
    c = t.open(); a = add(c, t.sine()); aux = c("aux.create", start=0, end=4, lane=3)["id"]
    c("send.create", id=a, aux=aux)
    c("project.save_as", path=t.path("p1", "a.objekat"))
    first = c("tab.list")["tabs"][0]["id"]
    c("selection.set", ids=[a]); c("clipboard.copy")
    c("tab.new"); c("transport.seek", seconds=0)
    new = c("clipboard.paste")["ids"][0]
    t.check("the send to an aux that did not follow is gone", not c("object.get", id=new).get("sends"))
    d = c("app.dialogs")["dialogs"]
    t.check("…and it is said", any(x["title"] == "Sends removed" for x in d), d)
    c("app.dialogs", clear=True)
    c("tab.select", id=first); c("selection.set", ids=[a, aux]); c("clipboard.copy")
    c("tab.new"); c("clipboard.paste")
    t.check("nothing is said when the aux came along", not any(x["title"] == "Sends removed" for x in c("app.dialogs")["dialogs"]), c("app.dialogs"))


@section("I-PRJ-03")
def cancel_load(t):
    c = t.open(); src = t.sine()
    heavy = [add(c, src, lane=i) for i in range(12)]
    for h in heavy:
        for _ in range(3): c("plugin.add", host=h, identifier=APPLE_AU[0], format=APPLE_AU[1])
    big = t.path("big", "b.objekat"); saved(c, big)
    c("project.new"); kept = add(c, src, name="kept"); c("plugin.add", host=kept, identifier=APPLE_AU[0], format=APPLE_AU[1])
    c("project.save_as", path=t.path("small", "s.objekat")); c.idle()
    c("object.set_gain", ids=[kept], db=-6); c.idle()
    before = c.export(t.path("before.wav"))
    out = {}; c2 = t.connect(c.sock, c.proc)
    def opening():
        try: out["r"] = c2("tab.open", path=big)
        except Exception as e: out["r"] = e
    th = threading.Thread(target=opening); th.start()
    while th.is_alive() and c.fails("project.cancel_load"): pass
    th.join(60)
    t.check("the opening answers that it was cancelled", isinstance(out["r"], Exception), out["r"])
    t.check("one tab, the one that was there", len(c("tab.list")["tabs"]) == 1, c("tab.list"))
    t.check("its object is there", [o["id"] for o in c("object.list")["objects"]] == [kept], c("object.list"))
    t.check("still modified", c("app.info").get("dirty") is True, c("app.info").get("dirty"))
    c.idle()
    t.check("and it sounds as before", louder(before, c.export(t.path("after.wav"))) < EPS)
    c("edit.undo"); t.check("its undo history too", abs(c("object.get", id=kept).get("gain_db", 0)) < 1e-6, c("object.get", id=kept))


def consolidated(t, c, oid):
    c("project.save_as", path=t.path("cons", "c.objekat"))
    r = c("consolidate.make", id=oid); c.job(r); c.idle()


@section("M-GRP-25")
def detach_speed(t):
    c = t.open(); a = add(c, t.sine(), start=1); consolidated(t, c, a)
    inst = c("object.list")["objects"][0]["id"]
    c("object.set_speed", id=inst, ratio=1.5); c.idle()
    e = c.fails("consolidate.unmake", placement=inst)
    t.check("refused, and says what to pass", e and "normal_speed" in str(e), e)
    t.check("nothing changed: still detachable", c.fails("consolidate.unmake", placement=inst) is not None)
    t.check("accepted with normal_speed", c("consolidate.unmake", placement=inst, normal_speed=True)["still_linked"] is False)


@section("M-GRP-26")
def consolidate_before_zero(t):
    c = t.open(); src = t.path("sweep.wav"); B.make_sine(src, 3.0, 330.0, -12.0)
    c("project.set_tempo", bpm=117)
    twin = add(c, src, start=1.0, lane=0)
    g = c("group.create", ids=[twin])["id"]
    p = t.path("neg", "n.objekat"); saved(c, p)
    consolidated(t, c, g); want = c.export(t.path("want.wav"), 0, 5)   # the same object consolidated after 0
    def before_zero(d):
        for o in objects(d): o["startTime"] -= 2.0
    rewrite(p, before_zero); c("project.open", path=p); c.idle()
    t.check("the group begins at -1 s", abs(c("object.get", id=g)["start"] + 1.0) < 1e-6, c("object.get", id=g))
    cut = c.export(t.path("cut.wav"), 0, 3)
    consolidated(t, c, g)
    inst = c("object.list")["objects"][0]["id"]
    got = c.export(t.path("cut2.wav"), 0, 3)
    t.check("consolidated at -1 s, what is heard after 0 is the same", louder(cut, got) < 1e-3, louder(cut, got))
    c("object.move", id=inst, start=1.0, snap=False); c.idle()
    got = c.export(t.path("got.wav"), 0, 5)
    t.check("moved to 1 s, the part that was before 0 plays too", louder(want, got) < 1e-3, louder(want, got))


@section("I-GRP-11")
def leave_edit(t):
    c = t.open(); a = add(c, t.sine()); consolidated(t, c, a)
    inst = c("object.list")["objects"][0]["id"]
    c("consolidate.edit_begin", placement=inst)
    t.check("nothing changed: leaving asks nothing", c("consolidate.edit_cancel")["editing"] is False)
    c("consolidate.edit_begin", placement=inst)
    root = c("consolidate.state")["content_root_id"]
    c("object.set_gain", ids=[root], db=-9)
    e = c.fails("consolidate.edit_cancel")
    t.check("changed: refused, says what to pass", e and "discard" in str(e), e)
    t.check("…and the edit is still open", c("consolidate.state")["editing"] is True)
    t.check("accepted with discard", c("consolidate.edit_cancel", discard=True)["editing"] is False)


def armed_zone(t, c, save=True):
    if save: c("project.save_as", path=t.path("rec", "r.objekat"))
    c("input.enable")
    r = c("rec.drop", first=0, count=1, lane=0, time=0.0, visible_secs=20.0)
    c.idle()
    zone = c("object.list")["objects"][0]["id"]
    c("rec.arm", group=zone, on=True); return zone


@section("M-AUD-07")
def card_locked(t):
    c = t.open(); armed_zone(t, c); st = c("audio.status")
    c("rec.start", seconds=0); time.sleep(1.0)
    for cmd, p in (("audio.set_buffer_size", {"frames": 256}), ("audio.set_sample_rate", {"hz": 48000})):
        e = c.fails(cmd, **p); t.check(cmd + " is refused during a recording", e and "recording" in str(e), e)
    t.check("the recording goes on", c("rec.status")["recording"] is True)
    c("rec.stop"); c.idle()
    t.check("and is accepted after", c.fails("audio.set_buffer_size", frames=256) is None)


@section("I-MID-15")
def record_refusals(t):
    c = t.open(); src = t.sine(); add(c, src)
    e = c.fails("rec.start"); t.check("nothing armed: said", e and "armed" in str(e), e)
    c("app.dialogs", clear=True)
    c("input.enable"); r = c("rec.drop", first=0, count=1, lane=0, time=1.0, visible_secs=20.0)
    d = c("app.dialogs")["dialogs"]
    t.check("dropped on an object: the reason is said", any("input" in x["info"].lower() for x in d), (r, d))
    c("project.new"); armed_zone(t, c, save=False)
    e = c.fails("rec.start"); t.check("project never saved: said", e and "saved" in str(e), e)
    c("input.disable")
    c.idle(1.0)
    e = c.fails("rec.start"); t.check("the input went away: said", e and ("input" in str(e) or "armed" in str(e)), e)


@section("M-APP-10")
def questions(t):
    c = t.open(); src = t.sine()
    a = add(c, src); b = add(c, src, lane=1); s = c("stem.add", name="Two")["id"]; c("stem.assign", stem=s, ids=[b])
    def state(): return json.dumps(c("project.get_state"), sort_keys=True)
    before = state(); e = c.fails("group.create", ids=[a, b])
    t.check("grouping objects of two stems is refused", e is not None, e)
    t.check("…and names the parameter and the stems", e and "stem" in str(e) and s in str(e), e)
    t.check("…nothing changed", state() == before)
    g = c("group.create", ids=[a, b], stem=s)["id"]
    t.check("with it, the group is made", c("object.get", id=g)["kind"] == "group")
    out = t.path("x.wav"); c.export(out); stamp = open(out, "rb").read()
    e = c.fails("export.run", path=out, format="wav")
    t.check("an export over a file is refused", e and "overwrite" in str(e), e)
    t.check("…the file is untouched", open(out, "rb").read() == stamp)
    t.check("with overwrite it runs", c.fails("export.run", path=out, format="wav", overwrite=True) is None); c.idle(1.0)
    before = state()
    c("timesel.set", start=1, end=2, all_lanes=True); e = c.fails("timesel.insert_time")
    t.check("inserting time through a group is refused", e and "join_groups" in str(e), e)
    t.check("…nothing changed", state() == before)
    c("timesel.set", start=1, end=2, all_lanes=True)
    t.check("with it, it goes", c.fails("timesel.insert_time", join_groups=True) is None)
    t.check("app.dialogs keeps the questions", len(c("app.dialogs")["dialogs"]) >= 3)
    c("app.set_dialog_policy", policy="assume_yes")
    t.check("an explicit policy answers for the script", c.fails("export.run", path=out, format="wav") is None)


if __name__ == "__main__": main(__doc__)
