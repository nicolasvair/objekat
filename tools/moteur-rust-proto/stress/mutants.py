#!/usr/bin/env python3
"""Que vaudraient nos tests face à une faute ? Chaque mutant change UN opérateur du moteur Rust, dans une copie ; on relève ceux que rien ne voit.

    ../build.sh d'abord ; mutants.py --work DIR [--n 60] [--seed 0] [--jobs 3] [--files clip,midi,...] [--at fichier.rs:ligne]

DIR : celui de verify.py (les rendus de Tracktion). Juge : cargo test, verify.py --compat, des parties de check_session.py, les invariants.
Un survivant n'est pas un bug : ou bien le changement est sans effet, ou bien ce code n'est gardé par rien, et c'est là qu'il faut chercher."""
import argparse, os, random, re, shutil, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__)); P = os.path.dirname(HERE); TARGET = "aarch64-apple-darwin"
a = argparse.ArgumentParser(); a.add_argument("--work", required=True); a.add_argument("--n", type=int, default=60); a.add_argument("--seed", type=int, default=0); a.add_argument("--jobs", type=int, default=3); a.add_argument("--files", default="auto,clip,disk,dsp,lib,map,midi,morph,rec"); a.add_argument("--at"); o = a.parse_args()
SWAP = [(r" < ", " <= "), (r" <= ", " < "), (r" > ", " >= "), (r" >= ", " > "), (r" == ", " != "), (r" != ", " == "), (r" \+ ", " - "), (r" - ", " + "), (r" \* ", " / "), (r" && ", " || "), (r" \|\| ", " && "), (r"\.min\(", ".max("), (r"\.max\(", ".min("), (r" \+= ", " -= "), (r"\btrue\b", "false"), (r"\bfalse\b", "true"), (r"([( ])!(?=[a-z])", r"\1"), (r"\b1\b", "2"), (r"\b0\b", "1")]
def sites(f):
    s = open("%s/engine/src/%s.rs" % (P, f)).read(); cut = s.find("#[cfg(test)]"); body = s[:cut] if cut > 0 else s; r = []; at = 0
    for n, l in enumerate(body.split("\n"), 1):
        code = re.sub(r"//.*", "", l)
        if not re.match(r"\s*(#|use |const |static |pub const|//|extern|assert)", l):
            for x, y in SWAP:
                for m in re.finditer(x, code):
                    if code[:m.start()].count('"') % 2 == 0 and "<" not in code[max(0, m.start() - 1):m.start()]: r.append((f, n, at + m.start(), at + m.end(), m.expand(y), l.strip()[:200]))
        at += len(l) + 1
    return r
rng = random.Random(o.seed); picks = []; files = o.files.split(",")
if o.at: f, n = o.at.split(":"); picks = [x for x in sites(f.replace(".rs", "")) if x[1] == int(n)]
else:
    all_ = {f: sites(f) for f in files}; [rng.shuffle(v) for v in all_.values()]
    while len(picks) < o.n and any(all_.values()):
        for f in files:
            if all_[f] and len(picks) < o.n: picks.append(all_[f].pop())
top = tempfile.mkdtemp(prefix="mutants", dir=o.work); env0 = dict(os.environ, MACOSX_DEPLOYMENT_TARGET="12.0", PYTHONPATH=os.path.dirname(P), PYTHONDONTWRITEBYTECODE="1", PATH=os.path.expanduser("~/.cargo/bin:") + os.environ["PATH"])
FW = re.search(r'^FW=\((.*?)\)', open(P + "/build.sh").read(), re.M | re.S).group(1).split()
def lab(k):
    d = "%s/%d/moteur-rust-proto" % (top, k); os.makedirs(d); subprocess.run("cp -Rc '%s'/*.py '%s'/engine '%s'/invariants '%s'/" % (P, P, P, d), shell=True, check=True); os.makedirs(d + "/build"); shutil.copy(P + "/build/spy.dylib", d + "/build"); shutil.copy(P + "/build/op-proto", d + "/build")
    os.symlink(os.path.dirname(P) + "/moteur-rust-etape0", "%s/%d/moteur-rust-etape0" % (top, k)); w = "%s/%d/work" % (top, k); os.makedirs(w); [subprocess.run(["cp", "-Rc", o.work + "/" + x, w + "/"], check=True) for x in ("projects", "A")]; return d, w
labs = [lab(k) for k in range(o.jobs)]; free = list(labs)
def judge(d, w):
    E = d + "/engine"; objs = [P + "/build/arm64/" + x for x in os.listdir(P + "/build/arm64") if x.endswith(".o")]
    parts = [["r0:groupes:sec", "bounds:latence", "place:latence", "listen:groupes", "toggle:groupes"], ["stuck", "notes", "voices", "same:groupes"], ["same:envois", "neutral:groupes", "joint:groupes", "seam:groupes", "shifted:groupes"]]
    def run(c, cwd, t=100, env=env0):
        try: return subprocess.run(c, cwd=cwd, capture_output=True, text=True, timeout=t, env=env).returncode
        except subprocess.TimeoutExpired: return "bloqué"
    r = run(["cargo", "build", "--release", "--offline", "--quiet", "--target", TARGET], E)
    if r: return "ne compile pas"
    if run(["cargo", "test", "--offline", "--quiet"], E): return "cargo test"
    if run(["clang++", "-arch", "arm64", "-mmacosx-version-min=12.0", *objs, E + "/target/" + TARGET + "/release/libobjproto.a", *FW, "-o", d + "/build/op-proto"], d) or run(["codesign", "-s", "-", "-f", d + "/build/op-proto"], d): return "lien"
    if r := run([sys.executable, "verify.py", "--work", w, "--compat", "--jobs", "2"], d): return "verify" + (" (bloqué)" if r == "bloqué" else "")
    for x in parts:
        if r := run([sys.executable, "check_session.py", "--work", w, *x], d): return "check_session" + (" (bloqué)" if r == "bloqué" else "")
    if r := run([sys.executable, "invariants/invariants.py", "--work", w, "--exe", d + "/build/op-proto", "--seed", "0", "--count", "8", "--jobs", "2"], d): return "invariants" + (" (bloqué)" if r == "bloqué" else "")
    disk = dict(env0, OP_STREAM_MB="0")      # sans quoi la lecture par morceaux ne sert jamais : ces projets tiennent en mémoire
    if r := run([sys.executable, "invariants/invariants.py", "--work", w, "--exe", d + "/build/op-proto", "--seed", "100", "--count", "5", "--jobs", "2"], d, env=disk): return "invariants, disque" + (" (bloqué)" if r == "bloqué" else "")
    return None
def one(x):
    f, n, i, j, new, line = x; d, w = free.pop(); q = "%s/engine/src/%s.rs" % (d, f); s = open(q).read(); t = time.time()
    try: open(q, "w").write(s[:i] + new + s[j:]); return x, s[i:j], judge(d, w), time.time() - t
    finally: open(q, "w").write(s); free.append((d, w))
tally = {}
try:
    d, w = labs[0]; r = judge(d, w); assert r is None, "le moteur intact est déjà refusé : " + str(r)
    with ThreadPoolExecutor(o.jobs) as ex:
        for x, old, r, t in ex.map(one, picks):
            tally[r or "SURVIT"] = tally.get(r or "SURVIT", 0) + 1
            print("%-16s %s.rs:%d  «%s» → «%s»  %.0f s%s" % (r or "SURVIT", x[0], x[1], old.strip(), x[4].strip(), t, "" if r else "\n      " + x[5]), flush=True)
finally: shutil.rmtree(top)
print(tally)
