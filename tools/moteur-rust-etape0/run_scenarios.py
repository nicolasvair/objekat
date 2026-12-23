#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Passe les scénarios headless sur un build instrumenté (llvm-cov), un profil fusionné par scénario.

    xcodebuild ... -derivedDataPath DD CLANG_COVERAGE_MAPPING=YES CLANG_COVERAGE_MAPPING_LINKER_ARGS=YES build
    ./run_scenarios.py --app DD/Build/Products/Debug/objekat.app --work /tmp/cov [--jobs 4] [--rt-jobs 2] [nom ...]

Isolation : chaque scénario a son propre HOME (préférences, presets, Settings.xml copiés) et passe par un
faux bundle dont l'exécutable est un script qui
  * ajoute --no-recent, et --virtual-audio quand le scénario demandait la vraie carte ;
  * REFUSE de lancer l'app sans --headless ;
  * écrit le profil en mode continu (%c), car beaucoup de scénarios tuent l'app (SIGKILL).
Le lancement est lu dans l'en-tête (docstring) de chaque scénario. Reprise : un scénario déjà passé est sauté.
"""
import argparse, ast, glob, json, os, re, shutil, signal, struct, subprocess, sys, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__)); TOOLS = os.path.dirname(HERE)
REAL_HOME = os.path.expanduser("~")
EXCLUDED = {
    **{n: "demande une fenêtre" for n in ("canvas_nested group_move_snap_drag modifiers navigation reveal "
       "shortcut_catalog_ui vertical_snap waveform_cache waveform_open_spill zoom_out nested_group_waveform").split()},
    "audio_device": "ouvre la vraie carte et une fenêtre", "input_device_real": "ouvre la vraie carte",
    "gain_migration": "demande un ancien build (format 24)",
}
# Arguments que l'en-tête ne permet pas de deviner. {app} {bin} {sock} {work}
ARGS = {
    "resample_quality": "{sock} {work}/p.objekat --label sinc --expect sinc --out {work}/sinc.json",
    "mix_batch": "{sock} {work}/omix --label cov --out {work}/mix.json",
    "export_background": "{sock} {work}/bg {work}/diag",
    "selection_send_scope": "{sock} {work}/sc", "fxlink_state_persistence": "--app={app}",
    "stem_plugin_state": "--app={app}", "diag_log": "{bin}", "speed_automation": "{sock} {work}/sc",
    "speed_drag": "{sock} {work}/sc", "zone_slivers": "{sock}", "file_changed": "{sock}",
}
WRAPPER = """#!/bin/sh
hl=0; au=0; nr=0
for a in "$@"; do case "$a" in --headless) hl=1;; --no-audio|--virtual-audio*) au=1;; --no-recent) nr=1;; esac; done
[ $hl = 1 ] || { echo "REFUS: lancement sans --headless" >&2; echo x >> "%(work)s/refused"; exit 97; }
[ $au = 1 ] || set -- "$@" --virtual-audio
[ $nr = 1 ] || set -- "$@" --no-recent
export LLVM_PROFILE_FILE="%(work)s/raw/%%p-%%m%%c.profraw"
exec "%(bin)s" "$@"
"""


def plan(name):
    text = open(os.path.join(TOOLS, "scenario_%s.py" % name)).read()
    doc = (ast.get_docstring(ast.parse(text)) or "").replace("\\\n", " ")
    launch = [l for l in doc.split("\n") if re.search(r"(objekat|\$A)\s+.*--api", l) and "--socket=" in l]
    flags = re.findall(r"--[a-z][\w-]*(?:=\S+)?", launch[0]) if launch else []
    if ARGS.get(name): args = ARGS[name]
    else:
        use = [l for l in doc.split("\n") if re.search(r"scenario_%s\.py\s+\S" % name, l)]
        rest = use[0].split("scenario_%s.py" % name)[1] if use else ""
        toks = [t for t in re.split(r"\s+", re.sub(r"\[.*", "", rest)) if t]
        if launch:
            args = "{sock}"
            if len(toks) > 1 and toks[1].startswith(("/", "<")):
                b = os.path.basename(toks[1])
                args += " {work}/trial/" + b if ".objekat" in b else " {work}/trial"
        else: args = "{app}"
    return flags if launch else None, args


def home(dst):
    os.makedirs(dst + "/Library/Application Support")
    os.makedirs(dst + "/Library/Preferences")
    src = REAL_HOME + "/Library/"
    for d in ("objekat", "Application Support/Objekat"):
        if os.path.isdir(src + d):
            subprocess.run(["cp", "-Rc", src + d, dst + "/Library/" + d], stderr=subprocess.DEVNULL)
    p = src + "Preferences/org.labelpeche.objekat.plist"
    if os.path.exists(p): shutil.copy(p, dst + "/Library/Preferences/")
    for d in ("Audio", "Python"):
        if os.path.isdir(src + d): os.symlink(src + d, dst + "/Library/" + d)


def patch_raw(path):
    """L'édition de liens laisse des enregistrements de fonction entièrement nuls ; llvm-profdata refuse alors
    tout le fichier (« number of counters is zero »). Chacun devient une copie du premier enregistrement valide
    (pointeurs relatifs décalés) : des comptes en double sur UNE fonction, aucune ligne couverte en plus."""
    with open(path, "r+b") as f:
        head = f.read(128)
        if len(head) < 128: return False
        n = struct.unpack_from("<Q", head, 24)[0]
        data = bytearray(f.read(n * 64))
        if n == 0 or len(data) < n * 64: return False
        nc = lambda i: struct.unpack_from("<I", data, i * 64 + 48)[0]
        ok = next(i for i in range(n) if nc(i))
        base = struct.unpack_from("<8Q", data, ok * 64)
        for j in range(n):
            if nc(j) == 0:
                r = list(base)
                r[2] = (r[2] - (j - ok) * 64) % 2 ** 64
                if r[3]: r[3] = (r[3] - (j - ok) * 64) % 2 ** 64
                struct.pack_into("<8Q", data, j * 64, *r)
        f.seek(128); f.write(data)
    return True


def run(name, o):
    out = os.path.join(o.work, name); done = out + ".json"
    if os.path.exists(done): return json.load(open(done))
    shutil.rmtree(out, ignore_errors=True)
    for d in ("raw", "trial", "sc", "bg", "diag", "omix", "tmp"): os.makedirs(os.path.join(out, d))
    app = out + "/objekat.app"; os.makedirs(app + "/Contents/MacOS")
    for e in os.listdir(o.app + "/Contents"):
        if e != "MacOS": os.symlink(o.app + "/Contents/" + e, app + "/Contents/" + e)
    binary = app + "/Contents/MacOS/objekat"
    with open(binary, "w") as f: f.write(WRAPPER % {"work": out, "bin": o.app + "/Contents/MacOS/objekat"})
    os.chmod(binary, 0o755)
    home(out + "/h")
    env = dict(os.environ, HOME=out + "/h", CFFIXED_USER_HOME=out + "/h", OBJ_SKIP_REAL_CARD="1")
    flags, args = plan(name)
    v = {"app": app, "bin": binary, "sock": out + "/s", "work": out}
    log = open(out + "/log.txt", "w"); t0 = time.time(); inst = None; code = None
    try:
        if flags is not None:
            f = [x for x in flags if not x.startswith(("--socket", "--diag-dir"))]
            if "--headless" not in f: f.append("--headless")
            if "--diag-log" in f: f.append("--diag-dir=" + out + "/diag")
            inst = subprocess.Popen([binary] + f + ["--socket=" + v["sock"]], env=env, start_new_session=True,
                                    stdout=open(out + "/app.log", "w"), stderr=subprocess.STDOUT)
            while not os.path.exists(v["sock"]) and time.time() - t0 < 90 and inst.poll() is None: time.sleep(.2)
            time.sleep(1)
        p = subprocess.Popen([sys.executable, "scenario_%s.py" % name] + [a.format(**v) for a in args.split()],
                             cwd=TOOLS, env=env, stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
        try: code = p.wait(o.timeout)
        except subprocess.TimeoutExpired: code = "timeout"
        try: os.killpg(p.pid, signal.SIGKILL)
        except OSError: pass
    finally:
        if inst:
            alive = inst.poll()
            try: os.killpg(inst.pid, signal.SIGTERM); inst.wait(8)
            except (OSError, subprocess.TimeoutExpired):
                try: os.killpg(inst.pid, signal.SIGKILL)
                except OSError: pass
            if alive is not None and code == 0: code = "app morte (%s)" % alive
    raws = [r for r in glob.glob(out + "/raw/*.profraw") if patch_raw(r)]; prof = out + ".profdata"; merge = None
    if raws:
        m = subprocess.run(["xcrun", "llvm-profdata", "merge", "-sparse", "--failure-mode=all", "-o", prof] + raws,
                           capture_output=True, text=True); merge = m.stderr.strip()[-300:]
        if os.path.exists(prof): shutil.rmtree(out + "/raw")
    shutil.rmtree(out + "/h", ignore_errors=True)   # clones APFS; les liens symboliques ne sont pas suivis
    r = {"name": name, "code": code, "seconds": round(time.time() - t0, 1), "launches": len(raws),
         "profile": os.path.exists(prof), "merge": merge, "refused": os.path.exists(out + "/refused")}
    json.dump(r, open(done, "w"))
    print("%-34s code=%-8s %6.1fs lancements=%d%s" % (name, code, r["seconds"], len(raws),
          "" if r["profile"] else "  SANS PROFIL"), flush=True)
    return r


if __name__ == "__main__":
    a = argparse.ArgumentParser(); a.add_argument("--app", required=True); a.add_argument("--work", required=True)
    a.add_argument("--jobs", type=int, default=4); a.add_argument("--rt-jobs", type=int, default=2)
    a.add_argument("--timeout", type=int, default=900); a.add_argument("--list", action="store_true")
    a.add_argument("names", nargs="*"); o = a.parse_args()
    o.app = os.path.abspath(o.app); o.work = os.path.abspath(o.work); os.makedirs(o.work, exist_ok=True)
    every = [os.path.basename(f)[9:-3] for f in sorted(glob.glob(TOOLS + "/scenario_*.py"))]
    names = o.names or [n for n in every if n not in EXCLUDED]
    if o.list:
        for n in names: print(n, *plan(n))
        sys.exit()
    # Temps réel (carte virtuelle cadencée sur l'horloge) : à part, moins en parallèle.
    rt = [n for n in names if "--no-audio" not in (plan(n)[0] or []) and
          (plan(n)[0] is not None or "virtual-audio" in open(TOOLS + "/scenario_%s.py" % n).read())]
    res = []
    for group, jobs in (([n for n in names if n not in rt], o.jobs), (rt, o.rt_jobs)):
        with ThreadPoolExecutor(jobs) as ex: res += list(ex.map(lambda n: run(n, o), group))
    json.dump({"results": res, "excluded": EXCLUDED}, open(o.work + "/summary.json", "w"), indent=1)
    print("%d scénarios, %d à code 0" % (len(res), sum(r["code"] == 0 for r in res)))
