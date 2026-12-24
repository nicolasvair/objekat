#!/usr/bin/env python3
"""Les scénarios de l'app sous les deux moteurs, côte à côte (docs/branchement_moteur_rust.md).

    run_both_engines.py --app APP --work DIR [--jobs 4] [--engines tracktion,rust] [--limit 170] NOM ...

NOM : `scenario_NOM.py`. Son en-tête dit comment il se lance : il reçoit une app, ou la socket d'une instance qu'on lui ouvre.
Aucun son, aucune fenêtre : `--headless`, carte simulée quand le scénario ne demande pas `--no-audio`. Une instance neuve par passage.
Un relais remplace l'exécutable : il ajoute `--engine=rust` devant ce que le scénario demande, puis lui laisse sa place (même pid).
Les sorties complètes restent dans DIR/logs. Ce qui compte : ce qui est vert sous Tracktion l'est aussi sous Rust.
"""
import argparse, os, re, shlex, shutil, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__))
a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True); a.add_argument("--jobs", type=int, default=4)
a.add_argument("--engines", default="tracktion,rust"); a.add_argument("--limit", type=float, default=170); a.add_argument("--card", default="--virtual-audio"); a.add_argument("names", nargs="+")
o = a.parse_args(); W = os.path.abspath(o.work); os.makedirs(W + "/logs", exist_ok=True)

def relay(engine):
    d = "%s/%s.app/Contents/MacOS" % (W, engine); os.makedirs(d, exist_ok=True); real = os.path.abspath(o.app) + "/Contents/MacOS/objekat"
    with open(d + "/objekat", "w") as f:
        f.write('#!/bin/sh\ncard=%s\nfor x in "$@"; do case "$x" in --no-audio|--virtual-audio*) card=;; esac; done\nexec %s %s $card "$@"\n' % (o.card, shlex.quote(real), "--engine=rust" if engine == "rust" else ""))
    os.chmod(d + "/objekat", 0o755); return "%s/%s.app" % (W, engine)
APPS = {e: relay(e) for e in o.engines.split(",")}

def one(job):
    k, name, engine = job; t0 = time.time(); script = "%s/scenario_%s.py" % (HERE, name); text = open(script).read(); log = "%s/logs/%s.%s.log" % (W, name, engine); app = None
    d = "%s/run/%s.%s" % (W, name, engine); shutil.rmtree(d, ignore_errors=True); os.makedirs(d); sock = "/tmp/ob%d.%d.sock" % (os.getpid(), k); proc = None
    use = re.search(r"scenario_%s\.py ([^\n;]*)" % name, text); start = re.search(r"objekat --headless([^\n]*)", text.replace("\\\n", " "))
    with open(log, "w") as f:
        if start and use and "sock" in use.group(1).split(" ")[0]:
            args = [x for x in shlex.split(start.group(1), comments=True) if x.startswith("--") and not x.startswith("--socket")]
            app = subprocess.Popen([APPS[engine] + "/Contents/MacOS/objekat", "--headless", *args, "--socket=" + sock], stdout=open(log + ".app", "w"), stderr=subprocess.STDOUT)
            for _ in range(600):
                if os.path.exists(sock): break
                time.sleep(.1)
            argv = [sock]
            for x in use.group(1).split()[1:]:
                if x.startswith("/tmp/"): argv.append(d + "/" + (os.path.basename(x) if "." in os.path.basename(x) else "trial"))
        elif use and "--app=" in use.group(1): argv = ["--app=" + APPS[engine]]
        else: argv = [APPS[engine]]
        f.write("%s\n" % argv); f.flush()
        try: code = subprocess.run([sys.executable, script, *argv], stdout=f, stderr=subprocess.STDOUT, timeout=o.limit, cwd=d).returncode
        except subprocess.TimeoutExpired: code = "délai"
    if app: app.terminate(); app.wait(20)
    if os.path.exists(sock): os.remove(sock)
    out = open(log).read(); bad = re.findall(r"^\s*(?:\[?FAIL|FAILED|KO|ÉCHEC|✗|NOT OK).*$", out, re.M | re.I)
    return name, engine, code, bad, out.strip().splitlines()[-1][:110] if out.strip() else "", time.time() - t0

# Un moteur après l'autre pour un même scénario : certains nomment leur socket en dur.
def both(job): return [one((2 * job[0] + i, job[1], e)) for i, e in enumerate(APPS)]
with ThreadPoolExecutor(o.jobs) as ex: res = {(r[0], r[1]): r for l in ex.map(both, enumerate(o.names)) for r in l}
worse = 0
for n in o.names:
    r = [res[(n, e)] for e in APPS]; lost = len(r) == 2 and r[0][2] == 0 and r[1][2] != 0; worse += lost
    print(("PERDU " if lost else "ok    " if all(x[2] == 0 for x in r) else "pareil") + " %-28s " % n + "   ".join("%s %s (%d éch., %.0f s)" % (x[1], x[2], len(x[3]), x[5]) for x in r), flush=True)
    if lost or "-v" in sys.argv: print("        " + "\n        ".join([x.strip()[:170] for x in r[-1][3][:8]] or [r[-1][4]]))
print("%d perdus sur %d" % (worse, len(o.names))); sys.exit(worse > 0)
