#!/usr/bin/env python3
"""Les scénarios de l'app, plusieurs à la fois.

    run_scenarios.py --app APP --work DIR [--jobs 4] [--limit 400] NOM ...
    run_scenarios.py --app APP --work DIR --liste tools/portage/scenarios.json     (ceux attendus verts sur ce système)

--plugins (app Rust) : chercher d'abord les plugins de la machine, dans un dossier jetable.
APP : un .app, ou l'exécutable seul. NOM : `scenario_NOM.py`. Son en-tête dit comment il se lance : il reçoit une app, ou la socket d'une instance qu'on lui ouvre.
Aucun son, aucune fenêtre : `--headless`, carte simulée quand le scénario ne demande pas `--no-audio`. Une instance neuve par passage.
Un relais remplace l'exécutable : il ajoute la carte simulée devant ce que le scénario demande, puis lui laisse sa place (même pid).
La vraie carte est interdite d'office (OBJ_SKIP_REAL_CARD=1) ; `audio_device` et `input_device_real` la demandent, ne pas les nommer. Passé le délai, le
scénario ET les instances qu'il a ouvertes sont arrêtés. Les sorties complètes restent dans DIR/logs.
"""
import argparse, json, os, re, shlex, shutil, signal, site, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
import app_launch
HERE = os.path.dirname(os.path.abspath(__file__)); os.environ.update(OBJ_SKIP_REAL_CARD="1", PYTHONUNBUFFERED="1")
UI = "--api --no-recent --language=en"                 # un scénario écrit pour l'app à l'écran : essayé sans écran
a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True); a.add_argument("--jobs", type=int, default=4)
a.add_argument("--limit", type=float, default=400); a.add_argument("--card", default="--virtual-audio"); a.add_argument("--liste"); a.add_argument("--plugins", action="store_true"); a.add_argument("names", nargs="*")
o = a.parse_args(); W = os.path.abspath(o.work); os.makedirs(W + "/logs", exist_ok=True)
if o.liste: o.names += json.load(open(o.liste))[{"darwin": "macos", "win32": "windows"}.get(sys.platform, "linux")]
if not o.names: a.error("aucun scénario nommé")

APP = W + "/app.app"; os.makedirs(APP + "/Contents/MacOS", exist_ok=True)
with open(APP + "/Contents/MacOS/objekat", "w") as f:
    f.write('#!/bin/sh\ncard=%s\nfor x in "$@"; do case "$x" in --no-audio|--virtual-audio*) card=;; esac; done\nexec %s $card "$@"\n' % (o.card, shlex.quote(app_launch.executable(o.app))))
os.chmod(APP + "/Contents/MacOS/objekat", 0o755)

if o.plugins:          # un dossier d'app jetable, le même pour tous, où les plugins de la machine sont cherchés une fois
    from objekat_cli import ObjekatClient
    os.makedirs(W + "/home", exist_ok=True); os.environ["PYTHONUSERBASE"] = site.getuserbase(); os.environ.update({k: W + "/home" for k in ("HOME", "CFFIXED_USER_HOME", "LOCALAPPDATA", "XDG_DATA_HOME")}); s = "/tmp/ob%d.sock" % os.getpid()
    p = subprocess.Popen([APP + "/Contents/MacOS/objekat", "--headless", "--api", "--no-recent", "--socket=" + s], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    while not os.path.exists(s) and p.poll() is None: time.sleep(.1)
    with ObjekatClient(s, timeout=200) as c: n = c.send("job.wait", {"id": c.send("plugin.scan")["job_id"], "timeout_ms": 180000}); print("plugins :", n.get("result", n).get("plugin_count"), flush=True)
    p.terminate(); p.wait(20)

def one(job):
    k, asked = job; name, *more = asked.split(); t0 = time.time();          # « nom cas… » : ces cas seulement
    script = "%s/scenario_%s.py" % (HERE, name); text = open(script).read(); log = "%s/logs/%s.log" % (W, name); app = None
    d = "%s/run/%s" % (W, name); shutil.rmtree(d, ignore_errors=True); os.makedirs(d); sock = "/tmp/ob%d.%d.sock" % (os.getpid(), k); proc = None
    use = re.search(r"scenario_%s\.py ([^\n;]*)" % name, text); sockets = use and "sock" in use.group(1).split(" ")[0]
    start = re.search(r"objekat --headless([^\n]*)", text.replace("\\\n", " ")); flags = start.group(1) if start else UI
    with open(log, "w") as f:
        if sockets:
            args = [x for x in shlex.split(flags, comments=True) if x.startswith("--") and not x.startswith("--socket")]
            app = subprocess.Popen([APP + "/Contents/MacOS/objekat", "--headless", *args, "--socket=" + sock], stdout=open(log + ".app", "w"), stderr=subprocess.STDOUT)
            for _ in range(600):
                if os.path.exists(sock): break
                time.sleep(.1)
            argv = [sock]
            for x in use.group(1).split()[1:]:
                if x.startswith(("/tmp/", "/path/to/scratch", "<scratch")): argv.append(d + "/" + (os.path.basename(x) if "." in os.path.basename(x) else "trial"))
        elif use and "--app=" in use.group(1): argv = ["--app=" + APP]
        elif use and "objekat/binary" in use.group(1): argv = [APP + "/Contents/MacOS/objekat"]
        else: argv = [APP]
        argv += more
        f.write("%s\n" % argv); f.flush()
        run = subprocess.Popen([sys.executable, script, *argv], stdout=f, stderr=subprocess.STDOUT, cwd=d, env=dict(os.environ, APP_LOG=log + ".app"), start_new_session=True)
        try: code = run.wait(o.limit)
        except subprocess.TimeoutExpired: code = "délai"
        try: os.killpg(run.pid, signal.SIGTERM)          # son groupe : ce qu'il a ouvert et n'a pas refermé
        except (ProcessLookupError, PermissionError): pass
        run.wait()
    if app:
        app.terminate()
        try: app.wait(20)
        except subprocess.TimeoutExpired: app.kill()
    if os.path.exists(sock): os.remove(sock)
    out = open(log).read(); bad = re.findall(r"^\s*(?:\[?FAIL|FAILED|KO|ÉCHEC|✗|NOT OK).*$", out, re.M | re.I)
    return name, code, bad, out.strip().splitlines()[-1][:110] if out.strip() else "", time.time() - t0

def told(job):
    r = one(job); print("  fini %-28s %s %.0f s  %s" % (r[0], r[1], r[4], r[3]), flush=True); return r
# Ce qui suit la lecture à l'oreille d'un chronomètre tourne seul, à la fin : une machine chargée y ferait des trous.
SEULS = ("live_cut", "transport_loop_ableton", "resample_quality", "complex_latency"); jobs = list(enumerate(o.names)); seul = lambda j: j[1].split()[0] in SEULS
with ThreadPoolExecutor(o.jobs) as ex: res = list(ex.map(told, [j for j in jobs if not seul(j)]))
res += [told(j) for j in jobs if seul(j)]
red = [r for r in res if r[1] != 0]
for r in red:
    print("ROUGE %-28s %s (%d éch., %.0f s)" % (r[0], r[1], len(r[2]), r[4])); print("        " + "\n        ".join([x.strip()[:170] for x in r[2][:8]] or [r[3]]))
print("%d rouges sur %d" % (len(red), len(res))); sys.exit(bool(red))
