#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The same ARA (Melodyne) sessions under the two engines, compared by the numbers.

One app, launched with and without `--engine=rust` (both headless, on a simulated card, one after the other). Each engine
makes and saves a session, then each engine opens BOTH: the archives cross, and every pair of files is compared.

  sources   44.1 and 48 kHz files, mono and stereo, a trimmed clip, a faded and filtered one, a nested one, a cut
  heard     the export of the whole, each object alone, with a session rendered at another rate than the file's
            (the only case where an untouched Melodyne leaves a trace, @see scenario_ara.py J)
  crossed   an archive made over ANOTHER file: what comes out is then the archive's work, not the file's
  played    under Rust, on a simulated card: the live play against its own export, from the head and from a seek
  handled   gestures drawn at random during the play (move, cut, delete, copy, undo), then the play against the export; a loop;
            nothing left open once the project is gone
  kept      notes, archive bytes, and a session saved again by the other engine

    ./scenario_ara_engines.py /path/to/objekat.app [--keep]        exit 0 / 1, 3 = no Melodyne
"""
import json, os, re, shutil, subprocess, sys, tempfile, time
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

args = [a for a in sys.argv[1:] if not a.startswith("--")]
if len(args) != 1: print(__doc__); sys.exit(2)
BIN = os.path.join(args[0], "Contents", "MacOS", "objekat")
WORK = tempfile.mkdtemp(prefix="arae_", dir="/tmp"); bad = 0

def check(what, good, more=""):
    global bad; bad += not good; print("  %s %s%s" % ("OK  " if good else "FAIL", what, "   " + str(more) if more != "" else ""), flush=True)
def db(x): return 20 * np.log10(x) if x > 0 else -999.0

def helpers():            # write_wav, read_wav, make_melody and make_sine, as scenario_ara.py has them
    s = open(os.path.join(HERE, "scenario_ara.py"), encoding="utf8").read(); g = {"np": np, "SR": 48000}
    exec("import math, wave", g)
    for n in ("write_wav", "read_wav", "make_sine", "make_melody"): exec(re.search(r"^def %s\(.*?(?=^\S)" % n, s, re.S | re.M).group(0), g)
    return g
H = helpers()

class App:
    def __init__(self, rust, card="--virtual-audio=sr:48000,bs:512"):      # 512: Tracktion renders at the card's block, and Melodyne's last millisecond depends on it (-72 dBFS from 256 to 512). `--no-audio` does not keep Tracktion off the real card
        self.rust, self.sock = rust, os.path.join(WORK, "r.sock" if rust else "t.sock"); self.log = open(self.sock + ".log", "a")
        self.p = subprocess.Popen([BIN, "--headless", card, "--api", "--no-recent", "--language=en", "--socket=" + self.sock] + ["--engine=" + ("rust" if rust else "tracktion")], stdout=subprocess.DEVNULL, stderr=self.log)
    def __enter__(self):
        for _ in range(240):
            if os.path.exists(self.sock): break
            time.sleep(.25)
        self.c = ObjekatClient(self.sock, timeout=900.0).__enter__(); self.send("app.set_dialog_policy", policy="assume_yes"); return self
    def __exit__(self, *_):
        self.c.__exit__(None, None, None); self.p.terminate()
        try: self.p.wait(20)
        except subprocess.TimeoutExpired: self.p.kill(); check("the app leaves when asked", False)
        if os.path.exists(self.sock): os.remove(self.sock)
    def send(self, m, **k): return self.c.send(m, k)
    def idle(self): self.send("wait_idle", timeout_ms=120000)
    def melodyne(self):
        self.send("plugin.scan")
        for _ in range(240):
            r = self.send("plugin.list_available", filter="melodyne")
            if not r["scanning"] and r["count"]: break
            time.sleep(1)
        return next((p["identifier"] for p in r["plugins"] if p["format"] == "VST3"), None)
    def ara(self, oid): self.send("plugin.add", host=oid, identifier=self.mel, format="VST3"); self.send("object.ara.wait_analysis", id=oid, timeout_ms=180000)
    def alone(self, oid, f, rate):
        j = self.send("object.render_isolated", id=oid, path=f, sample_rate=rate)["job_id"]; self.send("job.wait", id=j, timeout_ms=600000); return H["read_wav"](f)[0]
    def mix(self, f, rate):
        j = self.send("export.run", format="wav", sample_rate=rate, bit_depth=24, dithering=False, start=0.0, end=9.0, path=f, background=False)["job_id"]; self.send("job.wait", id=j, timeout_ms=600000); return H["read_wav"](f)[0]

FILES = {k: os.path.join(WORK, k + ".wav") for k in ("melody48", "sine44", "left48", "other48")}
H["make_melody"](FILES["melody48"], 8.0); H["make_sine"](FILES["sine44"], 8.0, rate=44100); H["make_sine"](FILES["left48"], 8.0, hz=330.0, stereo_left_only=True)
H["write_wav"](FILES["other48"], np.concatenate([H["read_wav"](FILES["melody48"])[0][4 * 48000:], H["read_wav"](FILES["melody48"])[0][:4 * 48000]]) * .9)      # as long, at the same rate, other notes

def build(a, manifest):
    s = a.send; s("project.new"); s("project.save_as", path=manifest); ids = {}
    def add(name, f, lane, start): ids[name] = s("object.add", path=FILES[f], lane=lane, start=start)["id"]; a.ara(ids[name]); return ids[name]
    add("whole", "melody48", 0, 0.0); add("rate", "sine44", 1, 0.5)
    t = add("trimmed", "melody48", 2, 1.0); s("object.set_duration", id=t, duration=3.3)
    f = add("shaped", "sine44", 3, 0.25); s("object.set_fade", id=f, **{"in": 0.7, "out": 0.4}); s("object.set_gain", ids=[f], db=-5.0); s("plugin.add", host=f, identifier="lowpass", format="TracktionInternal")
    n = add("nested", "left48", 4, 2.0); ids["group"] = s("group.create", ids=[n])["id"]
    c = add("cut", "melody48", 5, 0.1); a.idle(); s("object.split_at", ids=[c], seconds=3.7)
    s("object.set_gain", ids=[o["id"] for o in s("object.list")["objects"] if o["id"] != ids["group"]], db=-14.0); a.idle(); s("project.save"); return ids

def sources(manifest):
    out = []
    def walk(o):
        if isinstance(o, dict):
            if o.get("araSource"): out.append(o)
            for v in o.values(): walk(v)
        elif isinstance(o, list):
            for v in o: walk(v)
    walk(json.load(open(manifest, encoding="utf8"))); return out

def crossed(manifest, archive=True):   # the melody's archives, over another file of the same format: what is heard is then the archive's doing
    d = json.load(open(manifest, encoding="utf8"))
    def walk(o):
        if isinstance(o, dict):
            if o.get("araSource") and "melody48" in str((o.get("kind") or {}).get("filePath")): 
                o["kind"]["filePath"] = FILES["other48"]
                if not archive: o["araSource"].pop("archive", None)
            for v in o.values(): walk(v)
        elif isinstance(o, list):
            for v in o: walk(v)
    walk(d); p = manifest.replace(".objekat", "_x.objekat" if archive else "_n.objekat"); json.dump(d, open(p, "w")); return p

def ids_group(a): return next((o["id"] for o in a.send("object.list")["objects"] if o.get("type") == "group" or o.get("kind") == "group"), None)
def hear(a, manifest, tag):
    a.send("project.open", path=manifest); a.idle(); out = {}
    objs = a.send("object.list")["objects"]; notes = {}
    for o in objs:
        try:
            if a.send("object.ara.status", id=o["id"]).get("has_source"): a.send("object.ara.wait_analysis", id=o["id"], timeout_ms=180000); notes[o["id"]] = a.send("object.ara.notes", id=o["id"])["notes"]
        except ObjekatError: pass
    for rate in (48000, 44100):
        out["mix %d" % rate] = a.mix(os.path.join(WORK, "%s_%d.wav" % (tag, rate)), rate)
        for o in objs:
            if o["id"] in notes: out["%s %d" % (o["id"][:8], rate)] = a.alone(o["id"], os.path.join(WORK, "%s_%s_%d.wav" % (tag, o["id"][:8], rate)), rate)
    a.send("project.save"); return out, notes

rc = 1
try:
    made, heard = {}, {}
    for rust in (False, True):
        with App(rust) as a:
            a.mel = a.melodyne()
            if not a.mel: print("SKIP: no Melodyne VST3"); rc = 3; raise SystemExit(3)
            made[rust] = os.path.join(WORK, "made_%s" % ("r" if rust else "t"), "s.objekat"); os.makedirs(os.path.dirname(made[rust])); build(a, made[rust])
            check("%s: every source of its session has an archive" % ("Rust" if rust else "Tracktion"), len(sources(made[rust])) == 7 and all((o["araSource"].get("archive") or {}).get("data") for o in sources(made[rust])), len(sources(made[rust])))
    cases = {}
    for k, m in (("made by Tracktion", made[False]), ("made by Rust", made[True])): cases[k] = m; cases[k + ", crossed archive"] = crossed(m)
    cases = {"made by Tracktion, that file with no archive": crossed(made[False], False), **cases}      # first: Melodyne remembers an analysis as long as the app runs
    before = {k: sources(m) for k, m in cases.items()}
    for rust in (False, True):
        with App(rust) as a:
            for k, m in cases.items():           # each engine has its own copy: the second must not read what the first saved
                d = os.path.join(WORK, "%s_%s" % ("r" if rust else "t", re.sub(r"\W", "", k))); shutil.copytree(os.path.dirname(m), d)
                p = os.path.join(d, os.path.basename(m)); heard[k, rust] = (*hear(a, p, os.path.basename(d)), sources(p))
    print("\n-- played (Rust, simulated 48 kHz card)")
    with App(True, "--virtual-audio=sr:48000,bs:256") as a:
        for k in ("made by Tracktion", "made by Tracktion, crossed archive"):
            hear_p = os.path.join(WORK, "r_" + re.sub(r"\W", "", k), os.path.basename(cases[k])); a.send("project.open", path=hear_p); a.idle()
            for o in sources(hear_p): a.send("object.ara.wait_analysis", id=o["id"], timeout_ms=180000)
            ref = heard[k, True][0]["mix 48000"]; time.sleep(1.5)
            for at in (0.0, 2.5):
                a.send("transport.seek", seconds=at); time.sleep(.5); was = a.send("perf.audio_probe", action="stats"); a.send("perf.audio_probe", action="reset"); a.send("transport.play", seconds=at)
                while a.send("perf.audio_probe", action="stats")["kept"] < 4 * 48000: time.sleep(.05)
                p = os.path.join(WORK, "play.f32"); a.send("perf.audio_probe", action="dump", path=p); a.send("transport.stop"); now = a.send("perf.audio_probe", action="stats")
                y = np.fromfile(p, "<f4").reshape(-1, 2)[:4 * 48000]; x = ref[int(at * 48000):][:len(y)]; g = np.abs(x - y[:len(x)]).max(1)
                # Melodyne reads its file late when the play starts in the middle: 16 to 21 ms under Tracktion, 21 to 32 here (measured through a loopback).
                late = np.nonzero(g[:9600] > 1e-4)[0]; hole = (late[-1] + 1) / 48000 if len(late) else 0.0; e = float(g[int(hole * 48000):].max())
                check("%s, from %.1f s" % (k, at), e < 1e-4 and hole <= .045 and now["missed"] == was["missed"] and float(np.abs(y).max()) > .01, "gap %.1f dBFS after the first %.1f ms, peak %.1f, empty rings %d" % (db(e), hole * 1e3, db(float(np.abs(y).max())), now["missed"] - was["missed"]))
        # -- handled -------------------------------------------------------------------------------------------------
        import random; rnd = random.Random(12); stats = lambda: a.send("perf.audio_probe", action="stats"); was = stats(); a.send("transport.play", seconds=0.0); tally = {}
        for k in range(60):
            here = [o for o in a.send("object.list")["objects"] if o.get("parent") is None and o["id"] != ids_group(a)]; g = rnd.choice(("move", "cut", "delete", "copy", "undo", "undo")); o = rnd.choice(here)["id"] if here else None
            try:
                if g == "undo" or not o: a.send("edit.undo")
                elif g == "move": a.send("object.move", id=o, start=round(rnd.uniform(0, 3), 3))
                elif g == "cut": a.send("object.split_at", ids=[o], seconds=round(rnd.uniform(.5, 6), 3))
                elif g == "delete": a.send("object.remove", ids=[o])
                else: a.send("object.duplicate", ids=[o])
                tally[g] = tally.get(g, 0) + 1
            except ObjekatError as e: tally["refused " + g] = tally.get("refused " + g, 0) + 1; last = str(e)
            if a.send("transport.state")["position"] > 6: a.send("transport.play", seconds=0.0)
            time.sleep(rnd.uniform(0, .12))
        now = stats(); check("60 gestures while playing", now["missed"] == was["missed"], "%s, empty rings %d" % (tally, now["missed"] - was["missed"]))
        a.send("transport.stop"); a.idle(); time.sleep(1.5)
        ref = a.mix(os.path.join(WORK, "after.wav"), 48000); a.send("transport.seek", seconds=0.0); time.sleep(.5); a.send("perf.audio_probe", action="reset"); a.send("transport.play", seconds=0.0)
        while stats()["kept"] < 6 * 48000: time.sleep(.05)
        p = os.path.join(WORK, "play.f32"); a.send("perf.audio_probe", action="dump", path=p); a.send("transport.stop"); y = np.fromfile(p, "<f4").reshape(-1, 2)[:6 * 48000]; g = np.abs(ref[:len(y)] - np.clip(y, -1, 1)).max(1); e = float(g[2160:].max())
        n = stats(); a.send("project.save"); there = len(sources(hear_p)); check("then the play is still the export", e < 1e-4, "gap %.1f dBFS after 45 ms, peak %.1f, %d instances for %d sources, %d waiting" % (db(e), db(float(np.abs(y).max())), n["ara_held"], there, n["ara_shelved"])); check("one instance per source, none waiting", n["ara_held"] == there and n["ara_shelved"] == 0)
        A, Z = 48000, 48000 + 36000; a.send("debug.transport_loop", start=A / 48000, end=Z / 48000, enabled=True); a.send("transport.seek", seconds=1.0); time.sleep(.5); a.send("perf.audio_probe", action="reset"); a.send("transport.play", seconds=1.0)
        while stats()["kept"] < 5 * 36000: time.sleep(.05)
        a.send("perf.audio_probe", action="dump", path=p); a.send("transport.stop"); y = np.clip(np.fromfile(p, "<f4").reshape(-1, 2)[:5 * 36000], -1, 1).reshape(5, 36000, 2); g = np.abs(y - ref[A:Z]).max(2); e = float(g[:, 2160:].max())
        check("a 0.75 s loop, 5 turns", e < 1e-4, "gap %.1f dBFS after the first 45 ms of each turn; not yet right at the start of each: %s ms" % (db(e), ["%.0f" % ((np.nonzero(q[:9600] > 1e-4)[0][-1] + 1) / 48 if (q[:9600] > 1e-4).any() else 0) for q in g]))
        a.send("debug.transport_loop", start=0, end=1, enabled=False); a.send("project.new"); a.idle(); time.sleep(3); n = stats(); check("nothing left open once the project is gone", n["ara_held"] == 0 and n["ara_shelved"] == 0 and n["ara_opened"] == n["ara_closed"], {k: n[k] for k in ("ara_opened", "ara_closed", "ara_held", "ara_shelved")})
        check("no call the Rust engine lacks", not [m for m in a.send("perf.audio_probe", action="stats")["missing_calls"] if "ARA" in m], a.send("perf.audio_probe", action="stats")["missing_calls"])
    for k in cases:
        print("\n-- %s" % k); (xt, nt, st), (xr, nr, sr) = heard[k, False], heard[k, True]
        for n in xt:
            x, y = xt[n], xr[n]; m = min(len(x), len(y)); e = float(np.abs(x[:m] - y[:m]).max()); top = float(np.abs(x).max())
            check("%-16s" % n, len(x) == len(y) and e < 10 ** (-80 / 20) and top > .01, "gap %.1f dBFS, peak %.1f, frames %d / %d%s" % (db(e), db(top), len(x), len(y), "" if e < 1e-4 else ", worst at %.4f s" % (int(np.abs(x[:m] - y[:m]).max(1).argmax()) / float(n.split()[-1]))))
        def flat(ns): return {i: [(q["pitch"], round(q["start"], 3), round(q["duration"], 3), q.get("velocity")) for q in v] for i, v in ns.items()}
        check("same notes", flat(nt) == flat(nr), {i[:8]: (len(nt[i]), len(nr.get(i, []))) for i in nt})
        check("the session saved again keeps every source and archive", all(len(s) == len(before[k]) and all(o["araSource"]["archive"]["data"] for o in s) for s in (st, sr)), [len(s) for s in (before[k], st, sr)])
    print("\n-- is the archive read, or the file analysed again?")
    for rust in (False, True):
        x, n = heard["made by Tracktion, crossed archive", rust][:2]; y, m = heard["made by Tracktion, that file with no archive", rust][:2]; o = heard["made by Tracktion", rust][1]
        tell = lambda v: {i: [q["pitch"] for q in w] for i, w in v.items()}; g = max(float(np.abs(x[k] - y[k]).max()) for k in x if len(x[k]) == len(y[k]))
        check("%s: the notes are the archive's, not the file's" % ("Rust" if rust else "Tracktion"), tell(n) == tell(o) and tell(n) != tell(m), "sound with / without the archive: gap %.1f dBFS" % db(g))
    rc = 1 if bad else 0; print("\n%s" % ("all good" if not bad else "%d failed" % bad))
finally:
    if "--keep" in sys.argv or bad: print("kept: " + WORK)
    else: shutil.rmtree(WORK, ignore_errors=True)
sys.exit(rc)
