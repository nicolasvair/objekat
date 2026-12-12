#!/usr/bin/env python3
"""Banc de l'évaluation de l'audit perf du 2026-11-16 (docs/evaluation_audit_perf_2026-12-12.md).

Lance une instance headless, construit un projet de N clips (bip.wav sur 24 lanes) et chronomètre
les gestes de l'audit côté client (aller-retour socket + wait_idle) :
add, move, set_gain, undo du gain, split, puis collage de K objets et son undo.

    tools/bench_audit_perf.py --app path/objekat.app --sizes 300,1200 [--plugins 2] [--paste]
"""
import argparse, json, os, subprocess, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient

BIP = os.path.join(os.path.dirname(os.path.abspath(__file__)), "fixtures", "bip.wav")


def launch(app, sock):
    exe = os.path.join(app, "Contents", "MacOS", "objekat")
    if os.path.exists(sock):
        os.remove(sock)
    p = subprocess.Popen([exe, "--headless", "--api", "--no-audio", "--no-recent", "--language=en",
                          "--socket=" + sock], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for _ in range(300):
        if os.path.exists(sock):
            try:
                c = ObjekatClient(sock, timeout=600); c.connect(); return p, c
            except OSError:
                pass
        time.sleep(0.1)
    p.kill(); raise SystemExit("socket jamais apparu")


def timed(c, cmd, params=None, reps=1):
    out = []
    for _ in range(reps):
        t0 = time.perf_counter()
        r = c.send(cmd, params)
        t1 = time.perf_counter()
        c.send("wait_idle", {"timeout_ms": 600000})
        out.append(((t1 - t0) * 1000, (time.perf_counter() - t0) * 1000))
    out.sort()
    cmd_ms, total_ms = out[len(out) // 2]
    return "%.0f/%.0f" % (cmd_ms, total_ms), r


def build(c, n, plugins):
    c.send("project.new")
    cmds = [{"cmd": "object.add", "params": {"path": BIP, "lane": i % 24, "start": (i // 24) * 1.0}}
            for i in range(n)]
    for i in range(0, n, 200):
        c.send("batch", {"commands": cmds[i:i + 200], "coalesce": True})
    c.send("wait_idle", {"timeout_ms": 600000})
    ids = [o["id"] for o in c.send("object.list")["objects"]]
    if plugins:
        for oid in ids[: max(1, len(ids) // 2)]:
            for _ in range(plugins):
                if os.environ.get("BENCH_AU"):      # Release : pas de debug.*, un AU Apple
                    c.send("plugin.add", {"host": oid, "name": os.environ["BENCH_AU"], "format": "AudioUnit"})
                else:
                    c.send("debug.add_test_plugin", {"host": oid, "type": "gainTester", "gain_db": 0})
        c.send("wait_idle", {"timeout_ms": 600000})
    return ids


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--app", required=True)
    ap.add_argument("--sizes", default="300,1200")
    ap.add_argument("--plugins", type=int, default=0)
    ap.add_argument("--paste", action="store_true")
    ap.add_argument("--reps", type=int, default=5)
    ap.add_argument("--sample", default="", help="fichier : sample(1) du pid pendant le collage")
    a = ap.parse_args()
    sock = os.path.join(tempfile.gettempdir(), "objbench_%d.sock" % os.getpid())
    proc, c = launch(a.app, sock)
    res = {}
    try:
        for n in [int(x) for x in a.sizes.split(",")]:
            ids = build(c, n, a.plugins)
            r = {"n": len(ids)}
            target = ids[len(ids) // 2]
            r["add"], added = timed(c, "object.add", {"path": BIP, "lane": 30, "start": 500.0})
            r["move"], _ = timed(c, "object.move", {"id": target, "start": 300.0}, a.reps)
            r["gain"], _ = timed(c, "object.set_gain", {"ids": [target], "db": -3, "relative": True}, a.reps)
            r["undo_gain"], _ = timed(c, "edit.undo", None, a.reps)
            r["split"], _ = timed(c, "object.split_at", {"ids": [target], "seconds": 300.2})
            if a.paste:
                c.send("selection.all")
                c.send("edit.copy")
                c.send("transport.seek", {"seconds": 2000.0})
                smp = None
                if a.sample:
                    smp = subprocess.Popen(["sample", str(proc.pid), "15", "1", "-file", a.sample + "_%d.txt" % n],
                                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
                    time.sleep(0.5)
                r["paste"], _ = timed(c, "edit.paste")
                if smp: smp.wait()
                r["undo_paste"], _ = timed(c, "edit.undo")
            res[n] = r
            print(json.dumps({k: (round(v, 1) if isinstance(v, float) else v) for k, v in r.items()}),
                  flush=True)
    finally:
        try: c.close()
        except Exception: pass
        proc.terminate()
        try: proc.wait(10)
        except Exception: proc.kill()


if __name__ == "__main__":
    main()
