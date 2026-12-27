#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The audio settings locked to a project (M-AUD-08, M-AUD-09, I-AUD-09), on virtual cards. No hardware, no window.

Two output cards, "OBJ Virtual" (the machine's, 48 kHz) and "OBJ Virtual Out 2", and a second input card.

  file     the locks are written, read back, taken at the opening; an old project has none; refused changes under a lock
  tabs     two tabs locked at 44.1 and 48 kHz, one free: each finds its own, the free one the machine's; playback stops
  absent   the locked card goes while playing: silence, no other card, said; the project is edited, saved, exported; it
           comes back: taken again. Opened while it is absent. Lock removed while it is absent.
  input    the same for the input card; the take under way is kept
  random   a walk of locks, tabs, cards unplugged: the project in front always has its settings, the machine gets its own back

    ./scenario_audio_locks.py /path/to/objekat.app [section ...]      (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import atexit, hashlib, json, os, random, shutil, subprocess, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

APP = sys.argv[1]
WANT = sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SETTINGS = os.path.expanduser("~/Library/objekat/Settings.xml")
WORK = tempfile.mkdtemp(prefix="objlocks-")
A, B, MIC = "OBJ Virtual", "OBJ Virtual Out 2", "OBJ Virtual In 2"
ko = 0


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:400]), flush=True)
    ko += not cond


class App:
    n = 0

    def __init__(self, spec="in:2,in2:2,out2:2,sr:48000,sr2:48000,bs:256"):
        App.n += 1
        self.sock = os.path.join("/tmp", "objlk%d-%d.sock" % (os.getpid(), App.n))
        args = [BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + self.sock, "--virtual-audio=" + spec]
        if os.environ.get("ENGINE") == "rust":
            args.append("--engine=rust")
        self.p = subprocess.Popen(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        atexit.register(self.p.kill)      # an assertion that throws leaves nothing running
        for _ in range(240):
            if os.path.exists(self.sock):
                break
            time.sleep(0.25)
        self.c = ObjekatClient(self.sock)
        self.c.connect()
        self("app.set_dialog_policy", policy="assume_yes")

    def __call__(self, m, **k):
        return self.c.send(m, k or None)

    def refused(self, m, **k):
        try:
            self.c.send(m, k or None)
            return None
        except ObjekatError as e:
            return str(e)

    def st(self):
        return self("audio.status")

    def until(self, f, t=6.0):
        end = time.time() + t
        while True:
            s = self.st()
            if f(s) or time.time() > end:
                return s
            time.sleep(0.05)

    def lock(self, s, on=True):
        return self("audio.lock", setting=s, on=on)

    def plug(self, present, card="output"):
        self("audio.virtual.set_present", present=present, card=card)

    def end(self):
        self.p.terminate()
        try:
            self.p.wait(timeout=20)
        except Exception:
            self.p.kill()
        if os.path.exists(self.sock):
            os.remove(self.sock)


def tone(path, sec=20, hz=440):
    import math, struct
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
        w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(2 * math.pi * hz * i / 48000))) for i in range(int(sec * 48000))))


TONE = os.path.join(WORK, "tone.wav")
tone(TONE)


def project(a, name):
    a("project.new")
    a("object.add", path=TONE, lane=0, start=0.0)
    path = os.path.join(WORK, name, name + ".objekat")
    os.makedirs(os.path.dirname(path), exist_ok=True)
    a("project.save_as", path=path)
    return path


def front(a):
    return next(t["id"] for t in a("tab.list")["tabs"] if t["active"])


def is_on(s, card, rate=None, buf=None):
    return s["device"] == card and (rate is None or s["sample_rate"] == rate) and (buf is None or s["buffer_size"] == buf) and s["running"]


def t_file():
    a = App()
    p = project(a, "file")
    l = a("audio.lock")
    check("a new project locks nothing", l["output"] is None and l["input"] is None and l["rate"] is None and l["buffer"] is None, l)
    raw = json.load(open(p))
    check("and writes nothing", "audioLocks" not in raw)
    a("audio.set_device", name=B); a("audio.set_sample_rate", hz=44100); a("audio.set_buffer_size", frames=512)
    for s in ("output", "input", "rate", "buffer"):
        a.lock(s)
    a("project.save_as", path=p)
    got = json.load(open(p)).get("audioLocks")
    check("the four are in the file", got == {"output": B, "input": {}, "sampleRate": 44100, "bufferSize": 512}, got)
    for m, k in (("audio.set_device", {"name": A}), ("audio.set_sample_rate", {"hz": 48000}),
                 ("audio.set_buffer_size", {"frames": 64}), ("audio.set_input_device", {"uid": MIC})):
        w = a.refused(m, **k)
        check("%s is refused under a lock" % m, w and "locked to the project" in w, w)
    a("transport.play"); time.sleep(0.3)
    check("it plays", a("transport.state")["playing"])
    a("project.new")
    s = a.until(lambda s: is_on(s, B))
    check("a new project: the machine's settings, a script's choices included", is_on(s, B, 44100, 512) and not a("audio.lock")["output"], s["text"])
    a.end()

    a = App()
    check("another day: the machine is on its own card", is_on(a.st(), A, 48000, 256))
    a("project.open", path=p)
    s = a.until(lambda s: is_on(s, B, 44100, 512))
    check("the project takes its card, its rate, its buffer", is_on(s, B, 44100, 512) and s["locks"]["output"] == B, s["text"])
    check("nothing to save after the opening", a("tab.list")["tabs"][0].get("dirty", False) is False, a("tab.list"))
    a("project.new")
    s = a.until(lambda s: is_on(s, A, 48000, 256))
    check("given back to the machine", is_on(s, A, 48000, 256), s["text"])
    a("project.open", path=p); a.lock("rate", False)
    s = a.until(lambda s: is_on(s, B, 48000, 512))
    check("the rate unlocked: the card's own again, the rest kept", is_on(s, B, 48000, 512), s["text"])
    old = json.load(open(p)); old.pop("audioLocks"); old["version"] = 56
    q = os.path.join(WORK, "file", "old.objekat"); json.dump(old, open(q, "w"))
    a("project.open", path=q)
    s = a.until(lambda s: is_on(s, A))
    check("a project of format 56: no lock, the machine's", is_on(s, A, 48000, 256) and a("audio.lock")["output"] is None, s["text"])
    a("audio.set_sample_rate", hz=96000); a.lock("rate"); a("project.save_as", path=q); a("project.new")
    raw = json.load(open(q)); raw["audioLocks"]["sampleRate"] = 192000; json.dump(raw, open(q, "w"))
    a("project.open", path=q); time.sleep(0.3)
    s = a.st()
    check("a rate the card does not offer: said, the card's kept, it plays", s["locks"]["unmet"] == ["rate"] and "lock" in s["notices"]["current"] and s["running"], s["locks"])
    a.end()


def t_tabs():
    a = App()
    p1 = project(a, "t44"); a("audio.set_sample_rate", hz=44100); a.lock("rate"); a("project.save_as", path=p1)
    first = a("tab.list")["tabs"][0]["id"]
    a("tab.new"); second = front(a)
    p2 = project(a, "t96"); a("audio.set_sample_rate", hz=96000); a.lock("rate"); a("audio.set_buffer_size", frames=64); a.lock("buffer"); a("project.save_as", path=p2)
    a("tab.new"); third = front(a)
    project(a, "free")
    s = a.st(); check("the free tab: the machine's rate and buffer", s["locks"]["rate"] is None and s["buffer_size"] == 64 or s["buffer_size"] == 256, s["text"])
    base = (s["sample_rate"], s["buffer_size"])
    want = {first: (44100, None), second: (96000, 64), third: base}
    for t in (first, second, third, second, first, third):
        playing = False
        a("transport.play"); time.sleep(0.15)
        a("tab.select", id=t)
        s = a.until(lambda s: s["sample_rate"] == want[t][0], 3)
        good = s["sample_rate"] == want[t][0] and (want[t][1] in (None, s["buffer_size"])) and s["device"] == A
        check("tab %s: its rate%s" % ("free" if t == third else want[t][0], "" if t != second else " and its buffer"), good, s["text"])
        check("  and playback has stopped", not a("transport.state")["playing"])
    a("transport.play"); time.sleep(0.6)
    st = a("transport.state")
    check("it plays again after all that", st["playing"] and st["position"] > 0.2, st)
    a.end()


def t_absent():
    a = App()
    p = project(a, "absent")
    a("audio.set_device", name=B); a.lock("output"); a("audio.set_sample_rate", hz=44100); a.lock("rate"); a("project.save_as", path=p)
    ref = os.path.join(WORK, "with.wav")
    export(a, ref)
    a("transport.play"); time.sleep(0.4)
    a.plug(False)
    s = a.until(lambda s: s["locks"]["awaited_output"] == B)
    check("the card goes while playing: waited for, no other taken", s["device"] is None and s["live"]["device"] is None and s["locks"]["awaited_output"] == B, s)
    check("said in the title and by the badge", B in s["text"] and "lock" in s["notices"]["current"] and s["notices"]["badge"], (s["text"], s["notices"]))
    check("playback has stopped", not a("transport.state")["playing"])
    time.sleep(1.5)
    check("still none after a moment", a.st()["live"]["device"] is None)
    w = a.refused("transport.play")
    check("it does not play, and says why", w and B in w and not a("transport.state")["playing"], w)
    oid = a("object.list")["objects"][0]["id"]
    a("object.move", id=oid, start=1.0); a("edit.undo"); a("edit.redo"); a("object.set_gain", ids=[oid], db=-6); a("edit.undo"); a("edit.undo")
    out = os.path.join(WORK, "without.wav")
    export(a, out)
    check("the export works, the same to the sample", open(ref, "rb").read()[-400000:] == open(out, "rb").read()[-400000:])
    a("project.save_as", path=p)
    a.plug(True)
    s = a.until(lambda s: is_on(s, B, 44100))
    check("it comes back: taken again at the locked rate", is_on(s, B, 44100) and not s["locks"]["awaited_output"] and "lock" not in s["notices"]["current"], s["text"])
    a("transport.play"); time.sleep(0.6)
    check("and it plays", a("transport.state")["position"] > 0.2)
    a("transport.stop")
    a("project.new"); a.until(lambda s: is_on(s, A))
    a.plug(False); time.sleep(0.3)
    check("a project without a lock does not care", is_on(a.st(), A))
    a("project.open", path=p)
    s = a.until(lambda s: s["locks"]["awaited_output"] == B)
    check("opened without its card: open, silent, waiting", s["live"]["device"] is None and len(a("object.list")["objects"]) == 1 and a.refused("transport.play"), s["text"])
    a.lock("output", False)
    s = a.until(lambda s: is_on(s, A))
    check("the lock removed: the machine's card, the other lock kept", is_on(s, A, 44100) and s["locks"]["rate"] == 44100, s["text"])
    a("transport.play"); time.sleep(0.5)
    check("and it plays", a("transport.state")["position"] > 0.2)
    a("project.new"); s = a.until(lambda s: is_on(s, A, 48000)); check("the machine's rate given back", is_on(s, A, 48000), s["text"])
    a("project.open", path=p); a.until(lambda s: s["locks"]["awaited_output"] == B)
    a("project.new"); s = a.until(lambda s: is_on(s, A, 48000)); check("from a waiting project to a free one: the machine's card opens", is_on(s, A, 48000, 256), s["text"])
    a.plug(True); time.sleep(0.4); check("the other card back: nobody takes it", is_on(a.st(), A))
    # No lock: the usual fallback (M-AUD-04).
    a("audio.set_device", name=B); a("transport.play"); time.sleep(0.2); a.plug(False)
    s = a.until(lambda s: is_on(s, A)); check("no lock: another card takes over", is_on(s, A), s["text"])
    a.end()


def t_input():
    a = App()
    p = project(a, "input")
    a("audio.set_input_device", uid=MIC); a.lock("input"); a("project.save_as", path=p)
    a("input.enable")
    s = a.st(); check("the inputs of the locked card", s["input_channels"] == 2 and s["input_device"]["uid"] == MIC, s)
    a.plug(False, "input")
    s = a.until(lambda s: s["locks"]["awaited_input"], 4); time.sleep(2.0); s = a.st()
    check("it goes: waited for, its inputs closed, the output untouched", s["locks"]["awaited_input"] == MIC and s["input_channels"] == 0 and is_on(s, A), s)
    w = a.refused("input.enable")
    check("no other card's inputs are opened", w and "not there" in w, w)
    a("transport.play"); time.sleep(0.4); check("the project still plays", a("transport.state")["position"] > 0.1); a("transport.stop")
    a.plug(True, "input")
    s = a.until(lambda s: s["input_channels"] == 2)
    check("it comes back: chosen and open again", s["input_channels"] == 2 and s["input_device"]["uid"] == MIC and not s["locks"]["awaited_input"], s)
    a("project.new"); s = a.st()
    check("a script's choice is the machine's: it stays", s["input_device"] and s["input_device"]["uid"] == MIC, s["input_device"])
    a("audio.set_input_device")
    a("project.open", path=p); s = a.st(); check("the project takes its input", s["input_device"] and s["input_device"]["uid"] == MIC, s["input_device"])
    a("project.new"); check("given back: the same card as the output", a.st()["input_device"] is None)
    a.end()


def t_random(seed):
    rnd = random.Random(seed)
    a = App()
    model = {}
    for i in range(3):
        if i: a("tab.new")
        project(a, "r%d-%d" % (seed, i)); model[front(a)] = {}
    plugged, machine = True, {"device": A, "sample_rate": 48000, "buffer_size": 256}
    cur, bad, journal = front(a), None, []
    offered = {"rate": [44100, 48000, 96000], "buffer": [64, 256, 512]}
    for n in range(45):
        k = rnd.choice(["tab", "tab", "plug", "lock", "lock", "unlock", "set"])
        lk = model[cur]
        waiting = "output" in lk and lk["output"] == B and not plugged
        if k == "tab":
            cur = rnd.choice(list(model)); a("tab.select", id=cur)
        elif k == "plug":
            plugged = not plugged; a.plug(plugged)
        elif k == "lock":
            s = rnd.choice(["output", "rate", "buffer"])
            if waiting:
                if s not in lk and a.refused("audio.lock", setting=s) is None: bad = "locked with no card"
            elif s not in lk:
                st = a.st(); a.lock(s); lk[s] = {"output": st["device"], "rate": st["sample_rate"], "buffer": st["buffer_size"]}[s]
        elif k == "unlock" and lk:
            s = rnd.choice(sorted(lk)); a.lock(s, False); del lk[s]
        elif k == "set" and not waiting:
            # A setting chosen, then locked at once: the free ones belong to the machine and are read below.
            s = rnd.choice(["output", "rate", "buffer"])
            if s in lk: continue
            if s == "output": a("audio.set_device", name=rnd.choice([A, B] if plugged else [A]))
            else: a({"rate": "audio.set_sample_rate", "buffer": "audio.set_buffer_size"}[s], **{"hz" if s == "rate" else "frames": rnd.choice(offered[s])})
            st = a.st(); a.lock(s); lk[s] = {"output": st["device"], "rate": st["sample_rate"], "buffer": st["buffer_size"]}[s]
        journal.append((n, k, dict(model[cur]), plugged))
        lk = model[cur]
        waiting = lk.get("output") == B and not plugged

        def good(s):
            if waiting:
                return s["live"]["device"] is None and s["locks"]["awaited_output"] == B
            return s["running"] and not s["locks"]["awaited_output"] and all(
                s[{"output": "device", "rate": "sample_rate", "buffer": "buffer_size"}[x]] == v for x, v in lk.items())
        s = a.until(good, 4)
        if not good(s): bad = bad or (journal[-4:], s["text"], s["locks"])
        if bad: break
    check("random %d: the project in front has its settings" % seed, not bad, bad)
    if not plugged: a.plug(True)
    for t in model:
        a("tab.select", id=t)
        for s in list(model[t]): a.lock(s, False)
    s = a.until(lambda s: is_on(s, a("audio.lock")["machine"]["output"]), 4)
    m = a("audio.lock")["machine"]
    check("random %d: nothing locked any more: the machine's" % seed, s["device"] == m["output"] and s["buffer_size"] == m["buffer"] and s["running"], (s["text"], m))
    a("transport.play"); time.sleep(0.5); check("random %d: it plays" % seed, a("transport.state")["position"] > 0.1)
    a.end()


def export(a, path):
    j = a("export.run", format="wav", sample_rate=48000, dithering=False, start=0, end=6, path=path)
    a("job.wait", id=j["job_id"], timeout_ms=60000)


def digest():
    return hashlib.sha256(open(SETTINGS, "rb").read()).hexdigest() if os.path.exists(SETTINGS) else None


if __name__ == "__main__":
    todo = {"file": t_file, "tabs": t_tabs, "absent": t_absent, "input": t_input,
            "random": lambda: [t_random(s) for s in (1, 2, 3)]}
    for k, f in todo.items():
        if WANT and k not in WANT: continue
        print("— " + k)
        f()
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko))
    sys.exit(1 if ko else 0)
