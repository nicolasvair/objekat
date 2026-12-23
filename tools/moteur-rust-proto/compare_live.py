#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Prototype du moteur Rust contre Tracktion EN LECTURE : même projet, même bloc, carte cadencée (aucun son).

    ./compare_live.py derive PROJET.objekat SORTIE.objekat       # projet que les deux moteurs savent jouer
    ./compare_live.py run --app APP_RELEASE [--block 64] [--from 0] [--seconds 10] [--hosts 0] PROJET ...

Tracktion : app en Release, --virtual-audio. On compte les fils temps réel (priorité >= 47) et, à part, tout le processus.
Rust : op-proto live, processus entier (il ne contient que le moteur, JUCE et les plugins).
`derive` retire MIDI, automations, inversions ; déroule les boucles de groupe ; remplace les plugins tiers par des AU Apple.
"""
import argparse, copy, json, os, shutil, signal, subprocess, sys, time, uuid
HERE = os.path.dirname(os.path.abspath(__file__)); R = HERE + "/../.."; sys.path[:0] = [R + "/tools", HERE + "/../moteur-rust-etape0"]
SUBST = ["AudioUnit:Effects/aufx,lpas,appl", "AudioUnit:Effects/aufx,pmeq,appl", "AudioUnit:Effects/aufx,lmtr,appl"]

def derive(src, dst):
    d = json.load(open(src)); base = os.path.dirname(os.path.abspath(src)); k = [0]; tmpl = {}
    def plugins(l):
        out = []
        for p in l:
            if not p.get("isEnabled"): continue
            if p.get("fxBlock"):                                           # un rack : ses plugins, mis à la suite
                def dig(x):
                    if isinstance(x, dict):
                        if x.get("identifier") and x is not p: out.extend(plugins([x])); return
                        x = list(x.values())
                    if isinstance(x, list): [dig(y) for y in x]
                dig(p["fxBlock"]); continue
            if not p.get("identifier"): continue
            if "auf" in p["identifier"] or "aum" in p["identifier"]:
                p = dict(p, identifier=SUBST[k[0] % 3], formatName="AudioUnit", manufacturer="Apple"); k[0] += 1
                out.append({x: p[x] for x in ("id", "identifier", "formatName", "name", "manufacturer", "isEnabled") if x in p})
        return out
    def shift(i, dt):
        i = copy.deepcopy(i); i["id"] = str(uuid.uuid4()).upper(); i["startTime"] += dt
        for p in i["plugins"]: p["id"] = str(uuid.uuid4()).upper()
        for s in i.get("sends", []): s["id"] = str(uuid.uuid4()).upper()
        i["kind"]["children"] = [shift(c, dt) for c in i["kind"]["children"]] if "children" in i["kind"] else None
        if i["kind"]["children"] is None: del i["kind"]["children"]
        return i
    def item(i):
        t = i["kind"]["type"]
        if t == "midiClip" or i["kind"].get("isReversed"): return None
        i.pop("automation", None); i["plugins"] = plugins(i["plugins"])
        for s in i.get("sends", []): s.pop("plugins", None)
        if t == "clip":
            f = i["kind"]["filePath"]; i["kind"]["filePath"] = f if f.startswith("/") else base + "/" + f
        if t == "group":
            kids = [c for c in map(item, i["kind"]["children"]) if c]
            if i.pop("loopEnabled", False):
                a, b = i.get("loopRangeStart") or 0, i.get("loopRangeEnd") or 0; L = b - a
                if L > .01:
                    n = min(64, int(i["duration"] / L) + 1); end = i["startTime"] + i["duration"]
                    kids = [x for q in range(n) for x in (shift(c, q * L) if q else c for c in kids) if x["startTime"] < end]
            i["kind"]["children"] = kids
        return i
    d["items"] = [x for x in map(item, d["items"]) if x]; d["fxLinks"] = type(d.get("fxLinks", []))(); d["midiSequences"] = type(d.get("midiSequences", []))()
    for s in d["stems"]: s["plugins"] = plugins(s["plugins"])
    os.makedirs(os.path.dirname(os.path.abspath(dst)), exist_ok=True); json.dump(d, open(dst, "w"))
    n = [0, 0]
    def c(i): n[0] += 1; n[1] += len(i["plugins"]); [c(x) for x in i["kind"].get("children", [])]
    for i in d["items"]: c(i)
    print("%d objets, %d plugins" % tuple(n))

def PS(pid):
    v = 0
    for x in subprocess.run(["ps", "-o", "time=", "-p", str(pid)], capture_output=True, text=True).stdout.strip().split(":"): v = v * 60 + float(x)
    return v

def tracktion(o, proj):
    assert not o.real or os.environ.get("OBJEKAT_AUDIO_GUARD"), "vraie carte : lancer sous audio_state_guard.py run"
    from objekat_cli import ObjekatClient
    import cpu_threads as T
    w = "/tmp/olive-%d" % os.getpid(); shutil.rmtree(w, ignore_errors=True); os.makedirs(w + "/h/Library")
    subprocess.run(["cp", "-Rc", os.path.expanduser("~/Library/objekat"), w + "/h/Library/objekat"], stderr=subprocess.DEVNULL)
    env = dict(os.environ, HOME=w + "/h", CFFIXED_USER_HOME=w + "/h", OBJ_AUDIO_PROBE="1", OBJ_AUDIO_PROBE_MUTE="1")
    card = ["--virtual-audio=sr:%d,bs:%d" % (o.sr, o.block)]
    if o.real:                                        # vraie carte, sortie MUETTE : bloc et fréquence dans une COPIE des réglages
        import re
        card = []; f = w + "/h/Library/objekat/Settings.xml"; t = open(f).read()
        def fix(m):
            d = re.sub(r'\s(audioDeviceRate|audioDeviceBufferSize|audioInputDeviceName|audioDeviceInChans)="[^"]*"', "", m.group(0))
            return d.replace("<DEVICESETUP", '<DEVICESETUP audioDeviceRate="%d.0" audioDeviceBufferSize="%d"' % (o.sr, o.block), 1)
        t, n = re.subn(r"<DEVICESETUP[^>]*>", fix, t); assert n == 1; open(f, "w").write(t)
    p = subprocess.Popen([o.app + "/Contents/MacOS/objekat", "--headless", "--api", "--no-recent", "--language=en", *card, "--socket=" + w + "/s"],
                         env=env, stdout=open(w + "/log", "w"), stderr=subprocess.STDOUT, start_new_session=True)
    try:
        t = time.time()
        while not os.path.exists(w + "/s"):
            if time.time() - t > 90 or p.poll() is not None: raise RuntimeError("l'app ne démarre pas")
            time.sleep(.1)
        time.sleep(.5)
        with ObjekatClient(w + "/s", timeout=120) as c:
            st = c.send("audio.status"); print("  carte de l'app :", {k: v for k, v in st.items() if "device" in k or "rate" in k or "buffer" in k or "block" in k})
            c.send("project.open", {"path": os.path.abspath(proj)}); c.send("wait_idle"); time.sleep(2)
            def window(sec):
                q = T.LibprocSource(p.pid); a, t0 = q.sample(), time.time(); time.sleep(sec); b, t1 = q.sample(), time.time()
                rows = sorted(((b[k][0] - a.get(k, (0,))[0]) / (t1 - t0), b[k][1], b[k][2]) for k in b)[::-1]
                return rows
            idle = window(2)
            x0 = c.send("perf.xruns").get("count")
            c.send("transport.play", {"seconds": o.start}); time.sleep(.5); c.send("perf.audio_probe", {"action": "reset"})
            u = lambda: PS(p.pid); u0, t0 = u(), time.time(); play = window(o.seconds - .5); ps = (u() - u0) / (time.time() - t0); s = c.send("perf.audio_probe", {"action": "stats"}); x1 = c.send("perf.xruns").get("count")
        rt = lambda r: sum(x[0] for x in r if x[2] >= 47)
        q = s["probe"]
        print(json.dumps({"moteur": "tracktion", "bloc": q.get("block_size"), "coeurs_fils_audio": round(rt(play), 3), "coeurs_processus": round(sum(x[0] for x in play), 3), "coeurs_ps": round(ps, 3), "au_repos": round(sum(x[0] for x in idle), 3),
            "cpu_mean": q["cpu_mean"], "cpu_p99": q["cpu_p99"], "cpu_max": q["cpu_max"], "late": q["late_callbacks"], "xruns": (x1 or 0) - (x0 or 0), "fils": s.get("threads", {}).get("worker_threads"),
            "detail": [(round(x[0], 3), x[1][:22], x[2]) for x in play[:6]] if o.verbose else None}))
    finally:
        try: os.killpg(p.pid, signal.SIGTERM); p.wait(8)
        except Exception: os.killpg(p.pid, signal.SIGKILL)
        shutil.rmtree(w, ignore_errors=True)

if __name__ == "__main__":
    a = argparse.ArgumentParser(); a.add_argument("cmd", choices=["derive", "run"]); a.add_argument("args", nargs="+"); a.add_argument("--app"); a.add_argument("--block", type=int, default=64)
    a.add_argument("--from", dest="start", type=float, default=0); a.add_argument("--seconds", type=float, default=6); a.add_argument("--hosts", default="0"); a.add_argument("--repeat", type=int, default=1); a.add_argument("--sr", type=int, default=48000); a.add_argument("--real", action="store_true", help="vraie carte, muette ; à lancer sous tools/audio_state_guard.py run --"); a.add_argument("-v", dest="verbose", action="store_true")
    o = a.parse_intermixed_args()
    if o.cmd == "derive": derive(*o.args); sys.exit()
    for proj in o.args:
        print("==", os.path.basename(proj), "bloc", o.block, "de", o.start)
        for _ in range(o.repeat):
            tracktion(o, proj)
            for h in o.hosts.split(","):
                if subprocess.run(["pgrep", "-x", "xcodebuild"], capture_output=True).stdout: print("ATTENTION : un build tourne, mesure à refaire")
                r = subprocess.run([HERE + "/build/op-proto", "live", proj, "--block=%d" % o.block, "--from=%g" % o.start, "--seconds=%g" % o.seconds, "--hosts=" + h, "--sr=%d" % o.sr, "--count-allocs"] + ["--device=real"] * o.real, capture_output=True, text=True)
                try: j = json.loads(r.stdout[r.stdout.index('{"'):]); print("{'moteur': 'rust', 'hotes': %s," % h, " ".join("%s=%s" % (k, j[k]) for k in ("cores_app", "cores_hosts", "p50", "p99", "max", "over_budget", "late_chains_blocks", "late_callbacks", "xruns", "join_failures", "alloc_engine", "alloc_plugin")), flush=True)
                except ValueError: print(r.stderr[-300:])
