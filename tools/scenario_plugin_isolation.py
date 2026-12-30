#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""« Isoler les plugins » (S-PLG-10 to 16, M-AUD-14): plugins in other processes. Virtual cards only, Apple's own AudioUnits.

  sound    the same file isolated or not; the settings go and come back with the plugin; off, no host is left
  crash    a host dies while playing: playback goes on, the plugin is back with its settings; again and again: switched off, given another chance
  stuck    a plugin that does not answer is said, the app answers meanwhile; stopped, the others go on; crashes that name nobody are bounded
  latency  a latency that changes on the way is read, and what goes beside it is laid again
  render   an export during which a plugin dies writes no file and says so; the next one is right
  window   the window its host makes (never shown here): OBJEKAT's controls are in it, and what a hand does on them reaches the project
  modes    all but monitoring: the Main and the monitored chains stay; the kinds chosen; the lock, the file, a recording

    ./scenario_plugin_isolation.py /path/to/objekat.app [section ...]

Exit: 0 if every assertion passes.
"""
import atexit, json, os, shutil, subprocess, sys, tempfile, time, wave

import numpy as np

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

APP, WANT = sys.argv[1], sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
SR, ko, serial = 48000, 0, 0
WORK = tempfile.mkdtemp(prefix="objiso-")


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:400]), flush=True)
    ko += not cond


def app(card="in:2,out:4,sr:48000,bs:64", *more):
    global serial
    serial += 1
    sock = "/tmp/objis%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock, "--virtual-audio=" + card, *more],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_AUDIO_PROBE="1"))
    atexit.register(p.kill)
    for _ in range(240):
        if os.path.exists(sock): break
        time.sleep(0.25)
    c = ObjekatClient(sock); c.connect()
    def a(m, **k): return c.send(m, k or None)
    a.pid = p.pid
    a("app.set_dialog_policy", policy="assume_yes")
    return a


def samples(path):
    """[frames, channels], 16, 24 or 32 bits float."""
    import struct
    raw, pos = open(path, "rb").read(), 12
    while pos + 8 <= len(raw):
        cid, size = raw[pos:pos + 4], struct.unpack("<I", raw[pos + 4:pos + 8])[0]
        if cid == b"fmt ":
            _, ch, sr, _, _, bits = struct.unpack("<HHIIHH", raw[pos + 8:pos + 24])
        elif cid == b"data":
            b = raw[pos + 8:pos + 8 + size]
        pos += 8 + size + (size & 1)
    n = len(b) // (ch * bits // 8) * ch
    if bits == 24:
        u = np.frombuffer(b[:n * 3], np.uint8).reshape(-1, 3).astype(np.int32)
        x = ((u[:, 0] << 8 | u[:, 1] << 16 | u[:, 2] << 24) >> 8) / 8388608.0
    else:
        x = np.frombuffer(b[:n * bits // 8], "<f4" if bits == 32 else "<i2").astype(float)
        if bits == 16:
            x = x / 32768
    return x.reshape(-1, ch), sr


def refused(a, m, **k):
    try: a(m, **k); return False
    except ObjekatError as e: return e.code


def sound(name, x):
    f = os.path.join(WORK, name + ".wav")
    with wave.open(f, "wb") as w:
        w.setnchannels(1); w.setsampwidth(3); w.setframerate(SR)
        w.writeframes(b"".join(int(v).to_bytes(3, "little", signed=True) for v in np.round(np.clip(x, -1, 1) * 8388607)))
    return f


def noise(name, seed, seconds=6):
    """Low, soft noise: no jump of its own that would pass for a click, and never twice the same."""
    r = np.random.default_rng(seed).normal(size=seconds * SR + 400)
    k = np.hanning(200); k /= np.sqrt(np.sum(k ** 2))
    x = np.convolve(r, k, "valid")[:seconds * SR]
    x *= 0.1 / np.std(x); n = SR // 100; ramp = np.linspace(0, 1, n); x[:n] *= ramp; x[-n:] *= ramp[::-1]
    return sound(name, x)


def fresh(a, name):
    a("transport.stop"); a("project.new"); a("project.save_as", path=os.path.join(WORK, name, name + ".objekat"))
    return a("stem.list")["main"]


LOW, DLY = "AudioUnit:Effects/aufx,lpas,appl", "AudioUnit:Effects/aufx,dely,appl"


def rms(x): return 20 * np.log10(np.sqrt(np.mean(np.square(x))) + 1e-12) if len(x) else -240.0


def export(a, name):
    f = os.path.join(WORK, name + ".wav")
    r = a("export.run", format="wav", sample_rate=48000, bit_depth=24, dithering=False, start=0.0, end=4.0, path=f)
    a("job.wait", id=r["job_id"], timeout_ms=60000)
    return samples(f)[0]



def info(a): return a("plugin.isolation")


def of(a, p): return next((v for k, v in info(a)["plugins"].items() if k.upper() == p.upper()), {})


def until(f, seconds=15):
    end = time.time() + seconds
    while time.time() < end:
        try:
            if f(): return True
        except ObjekatError: pass
        time.sleep(0.1)
    return False


def isolate(a, mode, *kinds): a("audio.set_plugin_isolation", mode=mode, plugins=list(kinds))


def up(a, *ps): return until(lambda: all(of(a, p).get("alive") for p in ps))


def near(a, *ps): return until(lambda: all(of(a, p) and not of(a, p)["isolated"] and not of(a, p)["opening"] for p in ps) and info(a)["moving"] == 0)


def alive(pid):
    try: os.kill(pid, 0); return True
    except OSError: return False


def put(a, host, kind, value=None):
    p = a("plugin.add", host=host, identifier=kind, format="AudioUnit")["plugin"]["id"]
    if value is not None: a("plugin.set_param", plugin=p, index=0, value=value)
    return p


def value(a, p): return a("plugin.get_params", plugin=p)["params"][0]["value"]


def two(name, *more):
    """Two objects of noise, a low-pass on each, set apart."""
    a = app("in:2,out:4,sr:48000,bs:256", *more); main = fresh(a, name)
    o = [a("object.add", path=noise("n%d" % i, i + 1), lane=i, start=0)["id"] for i in range(2)]
    p = [put(a, o[0], LOW, 0.5), put(a, o[1], LOW, 0.25)]
    return a, main, o, p


def play(a): a("transport.seek", seconds=0); a("transport.play"); time.sleep(0.4)


def sound_():
    a, main, o, p = two("sound"); want = export(a, "near")
    check("off: nothing in another process", info(a)["mode"] == 0 and not info(a)["hosts"] and not of(a, p[0])["isolated"])
    isolate(a, "all"); check("on: both live elsewhere", up(a, *p), info(a))
    check("with their settings", abs(value(a, p[0]) - 0.5) < 1e-3 and abs(value(a, p[1]) - 0.25) < 1e-3, (value(a, p[0]), value(a, p[1])))
    got = export(a, "far"); check("the export is the same (%.0f dB)" % rms(got - want), got.shape == want.shape and rms(got - want) < -120)
    check("and it is heard", rms(want) > -60, rms(want))
    play(a); time.sleep(1); check("played with no silence of theirs", of(a, p[0])["silent_blocks"] == 0, of(a, p[0])); a("transport.stop")
    a("plugin.set_param", plugin=p[0], index=0, value=0.8); check("a value set there is read there", until(lambda: abs(value(a, p[0]) - 0.8) < 1e-3), value(a, p[0]))
    pids = info(a)["hosts"]; isolate(a, "off")
    check("off again: both are back", near(a, *p), info(a)); check("the setting changed there came along", abs(value(a, p[0]) - 0.8) < 1e-3, value(a, p[0]))
    check("no host is left", until(lambda: not any(alive(q) for q in pids), 40), pids)


def crash():
    a, main, o, p = two("crash"); isolate(a, "all"); up(a, *p); want = export(a, "before"); play(a)
    a("debug.isolation_fault", plugin=p[0], fault="crash"); t = time.time()
    check("a crash is seen", until(lambda: info(a)["falls"] >= 1, 5), info(a)); check("playback goes on", a("transport.state")["playing"])
    check("the plugin is back (%.1f s)" % (time.time() - t), up(a, *p)); a("transport.stop")
    check("with its settings", abs(value(a, p[0]) - 0.5) < 1e-3, value(a, p[0])); got = export(a, "after"); check("and its sound (%.0f dB)" % rms(got - want), rms(got - want) < -120)
    play(a)
    for _ in range(4):
        if of(a, p[0])["off"]: break
        n = info(a)["falls"]
        try: a("debug.isolation_fault", plugin=p[0], fault="crash")
        except ObjekatError: break
        until(lambda: info(a)["falls"] > n, 5); until(lambda: of(a, p[0])["off"] or of(a, p[0])["alive"], 8)
    check("again and again: switched off", until(lambda: of(a, p[0])["off"], 5), of(a, p[0])); check("the other one goes on", up(a, p[1]) and a("transport.state")["playing"])
    time.sleep(2); n = info(a)["falls"]; time.sleep(2); check("nothing is relaunched for ever", info(a)["falls"] == n)
    a("plugin.isolation", restart=p[0]); check("another chance: it is back", up(a, *p) and abs(value(a, p[0]) - 0.5) < 1e-3, of(a, p[0])); a("transport.stop")


def stuck():
    a, main, o, p = two("stuck"); isolate(a, "all"); up(a, *p); play(a)
    a("debug.isolation_fault", plugin=p[0], fault="freeze"); t = time.time(); a("plugin.get_state", plugin=p[0]); a("app.info"); d = time.time() - t
    check("the app answers meanwhile (%.1f s)" % d, d < 5)
    check("said not to answer", until(lambda: info(a)["not_answering"], 30), info(a)); check("playback goes on", a("transport.state")["playing"])
    q = info(a)["not_answering"]
    if q: a("plugin.isolation", stop=q[0]["request"])
    check("stopped: it is off", until(lambda: of(a, p[0])["off"], 10), of(a, p[0])); check("the other is back, or never left", up(a, p[1]), of(a, p[1]))
    a("plugin.isolation", restart=p[0]); check("another chance", up(a, *p), info(a))
    for _ in range(8):
        n = info(a)["falls"]
        try: a("debug.isolation_fault", plugin=p[1], fault="abort")
        except ObjekatError: break
        until(lambda: info(a)["falls"] > n, 5); until(lambda: of(a, p[1])["off"] or of(a, p[1])["alive"], 8)
    check("crashes that name nobody: bounded", until(lambda: of(a, p[1])["off"], 5), info(a)); n = info(a)["falls"]; time.sleep(3); check("no host is relaunched for ever", info(a)["falls"] == n, info(a))
    a("transport.stop")


def latency():
    a, main, o, p = two("latency"); isolate(a, "all"); up(a, *p); want = export(a, "l0"); l = of(a, p[0])["latency"]
    a("debug.isolation_fault", plugin=p[0], fault="latency", value=480)
    check("the new latency is read", until(lambda: of(a, p[0])["latency"] == l + 480, 5), of(a, p[0]))
    play(a); time.sleep(1); check("played with no silence", of(a, p[0])["alive"] and a("transport.state")["playing"]); a("transport.stop")


def render():
    a, main, o, p = two("render"); isolate(a, "all"); up(a, *p); want = export(a, "r0"); f = os.path.join(WORK, "dead.wav")
    r = a("export.run", format="wav", sample_rate=48000, bit_depth=24, dithering=False, start=0.0, end=4.0, path=f); a("job.wait", id=r["job_id"], timeout_ms=60000)
    check("an export is whole", os.path.exists(f)); got = export(a, "r1"); check("twice the same (%.0f dB)" % rms(got - want), rms(got - want) < -120)
    play(a); r = a("export.run", format="wav", sample_rate=48000, bit_depth=24, dithering=False, start=0.0, end=4.0, path=os.path.join(WORK, "both.wav"))
    a("debug.isolation_fault", plugin=p[0], fault="crash"); a("job.wait", id=r["job_id"], timeout_ms=60000); a("transport.stop")
    got = samples(os.path.join(WORK, "both.wav"))[0]; check("a crash of what is played is not the export's (%.0f dB)" % rms(got - want), rms(got - want) < -120)

    # Sound all along, through the Main too: killed once their sound is over, they would miss nothing.
    long_ = noise("long", 9, 60); [a("object.add", path=long_, lane=3, start=60 * i) for i in range(10)]; up(a, put(a, main, DLY))
    dead = os.path.join(WORK, "cut.wav"); live_ = set(info(a)["hosts"]); mine = lambda: {int(x) for x in subprocess.run(["pgrep", "-P", str(a.pid)], capture_output=True, text=True).stdout.split()}
    r = a("export.run", format="wav", sample_rate=48000, bit_depth=24, dithering=False, start=0.0, end=600.0, path=dead)
    seen = until(lambda: mine() - live_, 10); time.sleep(0.5); theirs = mine() - live_
    for q in theirs: os.kill(q, 9)
    try: end = a("job.wait", id=r["job_id"], timeout_ms=60000)
    except ObjekatError as e: end = {"error": str(e)}
    check("an export whose plugins die says so", seen and theirs and " » s'est arrêté pendant le rendu" in json.dumps(end, ensure_ascii=False) and "Â" not in json.dumps(end, ensure_ascii=False), (theirs, end))
    check("and writes no file", not os.path.exists(dead)); got, again = export(a, "r2"), export(a, "r3"); check("the next one is whole, and right (%.0f dB)" % rms(got - again), len(got) == len(want) and rms(got) > -60 and rms(got - again) < -120)


def window():
    a, main, o, p = two("window"); modes_ = (("unmonitored",), ("chosen", LOW), ("all",))
    ed = lambda **k: a("debug.isolated_editor", host=o[0], plugin=p[0], **k)
    trims = lambda: a("plugin.trims", plugin=p[0])
    for m in modes_:
        isolate(a, *m); up(a, p[0]); ed(open=True)
        check("%s: it has a layout" % m[0], until(lambda: ed()["layout"] and ed()["frame"][2], 10), ed()); r = ed(); l = r["layout"] or {}
        if not l: continue
        W, bar, e, under = l["window"], l["bar"], l["editor"], l["under"]
        check("one window, OBJEKAT's controls in it", l["one"] and all(k in l for k in ("leading", "trailing", "under")), l)
        check("never on screen", not l["shown"], l)
        check("the band: under the plugin, edge to edge, as wide as it", under[1] + under[3] == e[1] and under[0] == e[0] and under[2] == e[2], l)
        check("the bar: right above the plugin", e[1] + e[3] == bar[1], l)
        check("padlock at the left of the bar, presets at its right", all(bar[1] <= l[k][1] and l[k][1] + l[k][3] <= bar[1] + bar[3] for k in ("leading", "trailing")) and l["leading"][0] + l["leading"][2] <= l["trailing"][0] and l["trailing"][0] + l["trailing"][2] <= W[2], l)
        check("the frame the app knows is the whole window's", r["frame"][2:] == W[2:], r)
        ed(open=False); check("closed", not ed()["open"])
    ed(open=True); until(lambda: ed()["layout"], 10)
    ed(action={"begin": {}}); ed(action={"trims": {"_0": {"input": 4, "output": -4}}})
    check("the trims set there are the project's", until(lambda: trims()["input_db"] == 4 and trims()["output_db"] == -4, 5), trims())
    a("edit.undo"); check("one gesture, one undo", until(lambda: trims()["input_db"] == 0, 5), trims())
    play(a); a("debug.isolation_fault", plugin=p[0], fault="crash"); check("its host dies: the window is closed", until(lambda: not ed()["open"], 10), ed()); up(a, p[0]); a("transport.stop")
    ed(open=True); check("and opens again", until(lambda: ed()["layout"] and ed()["layout"]["one"], 10), ed())
    m = a("midi.create_clip", start=0.0, end=2.0, lane=3)["id"]; a("instrument.add", id=m, identifier="AudioUnit:Synths/aumu,dls ,appl"); i = a("instrument.list", id=m)["instruments"][0]["id"]; up(a, i)
    ei = lambda **k: a("debug.isolated_editor", host=m, plugin=i, **k)
    ei(open=True); check("an instrument: the same window", until(lambda: ei()["layout"] and ei()["layout"]["one"] and ei()["layout"].get("under"), 10), ei())


def modes():
    a, main, o, p = two("modes"); m = put(a, main, LOW, 0.9); d = put(a, o[1], DLY)
    a("input.enable"); a("timesel.set", start=0, end=4, lanes=[4]); g = a("rec.drop", lane=4, time=5, first=0, count=1)["group"]; q = put(a, g, LOW, 0.7)
    isolate(a, "unmonitored"); check("all but monitoring: the objects' are elsewhere", up(a, p[0], p[1], d), info(a))
    check("the Main's is not", near(a, m), of(a, m)); check("a group's nobody listens to is", up(a, q), of(a, q))
    a("rec.monitor", group=g, on=True); check("listened to, it comes back here", near(a, q), of(a, q)); check("with its settings", abs(value(a, q) - 0.7) < 1e-3, value(a, q))
    check("the others stay where they are", up(a, p[0], p[1], d)); a("rec.monitor", group=g, on=False)
    isolate(a, "chosen", DLY); check("the kinds chosen, and no other", up(a, d) and near(a, p[0], p[1], m, q), info(a))
    menu = lambda h, x: a("debug.isolation_menu", host=h, plugin=x)["menu"]
    check("the right click: ticked, or not", menu(o[1], d)["on"] and not menu(o[0], p[0])["on"] and menu(main, m)["refusal"] is None, menu(o[1], d))
    isolate(a, "all"); check("the whole session: the Main's too", up(a, p[0], p[1], d, m, q), info(a))
    isolate(a, "chosen", DLY); a("audio.lock", setting="other"); a("project.save")
    check("locked: the right click is greyed, and says why", bool(menu(o[1], d)["refusal"]), menu(o[1], d))
    check("locked: refused", refused(a, "audio.set_plugin_isolation", mode="off") == "invalid_state")
    folder = os.path.join(WORK, "modes"); path = next(os.path.join(folder, f) for f in os.listdir(folder) if f.startswith("modes.objekat"))
    other = json.load(open(path))["audioLocks"]["other"]; check("in the file", other.get("isolation") == "chosen" and other.get("isolated") == [DLY], other)
    b = app(); b("project.open", path=path); check("opened elsewhere: the same", up(b, d) and near(b, p[0], m), info(b))
    b("audio.lock", setting="other", on=False); check("another mode: no such line in the right click", b("debug.isolation_menu", host=o[1], plugin=d)["menu"] is None); check("unlocked: the machine's", until(lambda: info(b)["mode"] == 0, 5) and near(b, d), info(b))
    a("audio.lock", setting="other", on=False); a("rec.arm", group=g, on=True); a("transport.seek", seconds=0); a("rec.start"); time.sleep(0.6)
    check("during a recording: refused", refused(a, "audio.set_plugin_isolation", mode="off") == "invalid_state"); a("rec.stop")


if __name__ == "__main__":
    for n, f in (("sound", sound_), ("crash", crash), ("stuck", stuck), ("latency", latency), ("render", render), ("window", window), ("modes", modes)):
        if not WANT or n in WANT: print("— " + n, flush=True); f()
    shutil.rmtree(WORK, ignore_errors=True)
    print("\n" + ("ALL PASS" if not ko else "%d FAILED" % ko)); sys.exit(1 if ko else 0)
