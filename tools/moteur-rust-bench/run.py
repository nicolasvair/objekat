#!/usr/bin/env python3
"""Banc de latence Rust + C++ : lance les cas, un par un, et écrit une ligne JSON par cas.

    run.py check            le son est-il le même entre variantes ? allocations ? latence ajoutée ? crash ?
    run.py micro            coût d'un appel Rust -> C++, aller-retour nu entre deux processus
    run.py matrix [--blocks 64,32,128] [--repeat 3] [--seconds 5]
    run.py report FILE...   tableaux markdown

Une compilation en route avant ou après un cas le marque "disturbed": true ; `report` sépare ces cas.
--resume FICHIER complète une série interrompue.
"""
import argparse, json, os, statistics, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
BENCH = os.path.join(HERE, "build", "mrb-bench")
PING = os.path.join(HERE, "build", "mrb-pingpong")
LIGHT, HEAVY = "au:aufx:dely:appl", "au:aufx:mrev:appl"
BUSY = r"usr/bin/xcodebuild|swift-frontend|bin/clang|bin/rustc|usr/bin/ld"


def busy():
    return subprocess.run(["pgrep", "-f", BUSY], stdout=subprocess.DEVNULL).returncode == 0


def run(exe, *args, timeout=120):
    p = subprocess.run([exe, *args], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, timeout=timeout)
    if p.returncode != 0 or not p.stdout.strip():
        return {"error": p.returncode, "stderr": p.stderr[-300:], "args": args}
    d = json.loads(p.stdout.strip().splitlines()[-1])
    if p.stderr.strip():
        d["stderr"] = p.stderr.strip()[-300:]
    return d


def measured(exe, *args):
    before = busy()
    d = run(exe, *args)
    if before or busy():
        d["disturbed"] = True
    d["load1"] = round(os.getloadavg()[0], 2)
    return d


def out_file(kind):
    return os.path.join(HERE, "results", "%s-%s.jsonl" % (kind, time.strftime("%Y%m%d-%H%M%S")))


def check():
    bad = 0

    def ok(label, cond, detail=""):
        nonlocal bad
        bad += not cond
        print("%s  %s  %s" % ("ok  " if cond else "FAIL", label, detail), flush=True)

    for plug in (LIGHT, HEAVY):
        base = ["--plugin=" + plug, "--objects=20", "--chain=2", "--block=64", "--seconds=2"]
        r = {v: run(BENCH, "--variant=" + v, *base) for v in ("cpp", "rust", "chain", "batch", "hybrid")}
        r["cpp2"] = run(BENCH, "--variant=cpp", *base)
        for v, d in r.items():
            ok("%s %s = C++ au bit près" % (plug[8:12], v), d.get("hash") == r["cpp"].get("hash") and d.get("rms", 0) > 1e-4,
               "%s muets=%s rms=%s joins=%s %s" % (d.get("hash"), d.get("muted"), d.get("rms"), d.get("join_failures"), d.get("stderr", d.get("error", ""))))
    for v in ("cpp", "rust", "chain", "batch", "hybrid"):
        d = run(BENCH, "--variant=" + v, "--objects=20", "--chain=2", "--seconds=2", "--count-allocs")
        ok("%s : aucune allocation du moteur" % v, d.get("alloc_engine") == 0 and d.get("alloc_selftest", 0) >= 5,
           "moteur=%s plugins=%s temoin=%s" % (d.get("alloc_engine"), d.get("alloc_plugin"), d.get("alloc_selftest")))
        d = run(BENCH, "--variant=" + v, "--objects=20", "--chain=0", "--seconds=1", "--impulse")
        ok("%s : latence ajoutée 0" % v, d.get("added_latency_samples") == 0, str(d.get("added_latency_samples", d)))
    for v in ("batch", "hybrid", "chain"):
        d = run(BENCH, "--variant=" + v, "--objects=40", "--chain=2", "--seconds=4", "--kill-after=2")
        ok("%s : un hôte tué ne gêne pas les autres" % v, d.get("blocks_after_death", 0) > 500 and d.get("other_hosts_bad_blocks", 9) == 0,
           "blocs apres=%s genes=%s ratés au total=%s" % (d.get("blocks_after_death"), d.get("other_hosts_bad_blocks"), d.get("over_budget")))
    return bad


def micro():
    f = open(out_file("micro"), "w")
    jobs = [(BENCH, "--ffi")] + [(PING, "--kind=%d" % k, "--spin=%d" % s) for s in (0, 2000) for k in (0, 1, 2)]
    for j in jobs:
        d = measured(*j)
        print(json.dumps(d), file=f, flush=True)
        print(d, flush=True)


def matrix(blocks, repeat, seconds, variants, plugins, objects, extra, resume):
    path = resume or out_file("matrix")
    key = lambda d: (d["rep"], d["block"], d["plugin"], d["objects"], d["variant"])
    done = {key(json.loads(l)) for l in open(path)} if resume else set()
    print(path, flush=True)
    with open(path, "a") as f:
        for rep in range(repeat):                     # les variantes alternent : une dérive touche tout le monde
            for b in blocks:
                for p in plugins:
                    for n in objects:
                        for v in variants:
                            if v == "hybrid" and n < 5:
                                continue
                            if (rep, b, p, n, v) in done:
                                continue
                            d = measured(BENCH, "--variant=" + v, "--plugin=" + p, "--objects=%d" % n, "--chain=4",
                                         "--block=%d" % b, "--seconds=%g" % seconds, *extra)
                            d["rep"] = rep
                            print(json.dumps(d), file=f, flush=True)


def report(files):
    rows = {}
    for fn in files:
        for line in open(fn):
            d = json.loads(line)
            if "variant" not in d:
                print("ERREUR", d)
                continue
            rows.setdefault((d["plugin"][8:12], d["objects"], d["block"], d["variant"], d["workgroup"], d["wait"], bool(d.get("disturbed"))), []).append(d)
    print("| plugin | objets | bloc | variante | wg | wait | p50 | p99 | p99,9 | max | ratés / blocs | cœurs | n |\n|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    order = ["cpp", "rust", "chain", "batch", "hybrid"]
    for k in sorted(rows, key=lambda k: (k[0], k[2], k[1], k[4], k[5], order.index(k[3]), k[6])):
        r = rows[k]
        med = lambda x: statistics.median(d[x] for d in r)
        print("| %s | %d | %d | %s | %d | %d | %.1f | %.1f | %.1f | %.0f | %d / %d | %.2f | %d%s |" % (
            *k[:6], med("p50"), med("p99"), med("p999"), max(d["max"] for d in r), sum(d["missed"] for d in r), sum(d["blocks"] for d in r),
            statistics.median(d["cores_app"] + d["cores_hosts"] for d in r), len(r), " (compilation en cours)" if k[6] else ""))


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("cmd", choices=["check", "micro", "matrix", "report"])
    ap.add_argument("files", nargs="*")
    ap.add_argument("--blocks", default="64,32,128")
    ap.add_argument("--repeat", type=int, default=3)
    ap.add_argument("--seconds", type=float, default=5)
    ap.add_argument("--variants", default="cpp,rust,chain,batch,hybrid")
    ap.add_argument("--plugins", default=LIGHT + "," + HEAVY)
    ap.add_argument("--objects", default="1,50,200")
    ap.add_argument("--extra", default="")
    ap.add_argument("--resume")
    a = ap.parse_args()
    ints = lambda s: [int(x) for x in s.split(",")]
    if a.cmd == "check":
        sys.exit(1 if check() else 0)
    elif a.cmd == "micro":
        micro()
    elif a.cmd == "matrix":
        matrix(ints(a.blocks), a.repeat, a.seconds, a.variants.split(","), a.plugins.split(","), ints(a.objects), a.extra.split(), a.resume)
    else:
        report(a.files)
