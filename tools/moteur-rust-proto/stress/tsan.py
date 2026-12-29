#!/usr/bin/env python3
"""Accès concurrents : des sessions au hasard (gestes, montages, écoutes, prises, clavier, fichiers par pages) sous ThreadSanitizer, à l'heure.

    ../sanitize.sh tsan ; OBJ_STRESS_WORK=DIR tsan.py [GRAINE N JOBS] [--app]      DIR/projects : ceux de reference.py

--rt : les mêmes sessions sous RealtimeSanitizer (livré avec Rust stable), sur build/op-proto : tout ce qu'un fil du moteur fait qui peut attendre
le système (mémoire, verrou, fichier, sommeil). Attendus : le démarrage, et Stream::want (une page demandée) hors du fil de la carte (« CARTE »). Le témoin doit être vu, sinon rien n'est prouvé.
OP_EXTRA="--complex=1 --input-latency=256 --pairs=3" : la même chose, « Latence complexe » allumée ; les stems des projets reçoivent alors des latences et des sorties au hasard.
--app : non pas la session seule, mais le `Player` de l'app et tous ses fils (app.h).

Carte simulée. Les alertes sont rangées par endroit, sans celles du banc lui-même (session(), qui démarre et arrête ses fils)."""
import os, random, re, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
HERE = os.path.dirname(os.path.abspath(__file__)); W = os.environ["OBJ_STRESS_WORK"]; EXE = HERE + "/../build/tsan/op-proto"
EXTRA = os.environ.get("OP_EXTRA", "").split(); sys.path.insert(0, HERE)
RT = "--rt" in sys.argv
if RT: sys.argv.remove("--rt")
APP = "--app" in sys.argv
if APP: sys.argv.remove("--app")
s0, n, jobs = (int(x) for x in (sys.argv[1:4] + ["0", "20", "4"][len(sys.argv) - 1:]))
NAMES = ["groupes", "envois", "boucle_groupe", "midi_groupe", "midi", "sidechain", "latence", "rack_envois", "automation_groupe", "stems"]; out = W + "/tsan"; os.makedirs(out, exist_ok=True)
if RT:
    EXE = HERE + "/../build/op-proto"; root = subprocess.run([os.path.expanduser("~/.cargo/bin/rustc"), "--print", "sysroot"], capture_output=True, text=True).stdout.strip()
    subprocess.run(["clang", "-dynamiclib", "-arch", "arm64", HERE + "/rt.c", "-o", out + "/rt.dylib"], check=True)
    RTENV = dict(RTSAN_OPTIONS="halt_on_error=false", DYLD_INSERT_LIBRARIES=out + "/rt.dylib:" + root + "/lib/rustlib/aarch64-apple-darwin/lib/librustc-stable_rt.rtsan.dylib")
# La bibliothèque standard de Rust n'est pas instrumentée : ses barrières (OnceLock, dernier Arc) ne se voient pas. Vérifié à la main, à revoir si le code change.
# op_morph_prepare : `player.is_none()` lit un octet que `Player::clear` réécrit ; la réponse ne change pas.
STD = ("OnceLock", "drop_slow", "op_morph_prepare morph.rs:%d"% next(i for i, l in enumerate(open(HERE + "/../engine/src/morph.rs"), 1) if "while up != usize::MAX && so(up).player.is_none()" in l))
def path(n): return next(f for f in (W + "/projects/%s/%s.objekat" % (n, n), W + "/projects/%s/%s/%s.objekat" % (n, n, n)) if os.path.isfile(f))
def one(s):
    r = random.Random(s); a, b = path(r.choice(NAMES)), path(r.choice(NAMES)); t = 0; ev = ["0 play 0"]; rec = False
    if EXTRA:
        import latences, json; q = random.Random("latence %d" % s); x = []
        for k, f in enumerate((a, b)):
            d = json.load(open(f)); d["stems"] += [dict(d["stems"][0], id=latences.inv.uid(q), name="l%d" % i, plugins=[]) for i in range(2)]
            for i in latences.inv.every(d["items"]):
                if i["kind"].get("filePath", "/")[0] != "/": i["kind"]["filePath"] = os.path.dirname(f) + "/" + i["kind"]["filePath"]
            for i in d["items"]:
                if i["kind"]["type"] != "aux" and q.random() < .5: i["stemID"] = q.choice(d["stems"])["id"]
            x.append("%s/%d-%s.objekat" % (out, s, "ab"[k])); json.dump(latences.lay(d, q), open(x[-1], "w"))
        a, b = x
    for k in range(16):
        t += r.choice([500, 3000, 9000]); q = r.random()
        if q < .25: w = r.choice(["seek %d" % r.randrange(96000), "loop 4800 %d" % (4800 + r.randrange(300, 30000)), "loop 0 0", "stop", "play %d" % r.randrange(48000)])
        elif q < .55: w = "edit " + r.choice([a, b])
        elif q < .85: w = r.choice(["listen 0 2 1", "unlisten 0 2 1", "listen -1 3 2", "unlisten -1 3 2", "listen 0 keys", "unlisten 0 keys"])
        elif rec: w, rec = "recstop", False
        else: w, rec = "rec %s/%d-%d 0:2,4:1" % (out, s, k), True
        ev.append("%d %s" % (t, w))
    env = dict(os.environ, TSAN_OPTIONS="exitcode=0 history_size=4", OP_STREAM_KEEP_MB="0", OP_STREAM_MB="0")
    if RT: env.update(RTENV)
    p = subprocess.run([EXE, "app", a, b, path("groupes"), "--seed=%d" % s, "--seconds=5", "--out=" + out] + EXTRA, capture_output=True, text=True, env=env, timeout=300) if APP else subprocess.run([EXE, "session", a, "--device=paced", "--block=%d" % r.choice([64, 256]), "--seconds=3", "--workers=4", "--keys=" + ",".join("%d:%d:%d" % (r.randrange(100000), r.randrange(48, 72), r.randrange(100, 9000)) for _ in range(20)), "--script=" + "; ".join(ev)] + (["--count-allocs", "--witness"] if RT else []) + EXTRA, capture_output=True, text=True, env=env, timeout=300)
    for f in os.listdir(out):
        if f.startswith("%d-" % s): os.remove(out + "/" + f)
    return s, p.returncode, p.stderr, p.stdout
seen = {}; done = 0; toggled = 0
with ThreadPoolExecutor(jobs) as ex:
    for s, c, e, o in ex.map(one, range(s0, s0 + n)):
        if RT:
            done += 1; toggled += o.count("toggled"); w = e.split("ERROR: RealtimeSanitizer")[1:]
            if c or not any("pthread_mutex_lock" in x and "in session(" in x.split("#2")[0] + x.split("#1")[-1][:200] for x in w): print("graine", s, "code", c, "TÉMOIN PAS VU")
            for x in w:
                f = re.findall(r"#\d+ 0x\w+ in (.*?)(?:\+0x\w+ )?\((\S+?):", x); call = re.search(r"function `(.*?)`", x).group(1); mine = [re.sub(r"\(.*", "", a)[-60:] for a, b in f if b == "op-proto"][:3]
                k = ("CARTE " if "::callback(" in x else "") + call + " < " + " < ".join(mine)
                seen.setdefault(k, [0, s]); seen[k][0] += 1; open(out + "/rt-%d.txt" % s, "a").write(x)
            continue
        done += 1; toggled += int(re.search(r'"opened":(\d+)', o).group(1)) if APP and o else o.count("toggled"); w = e.split("WARNING: ThreadSanitizer")[1:]
        if c or not o: print("graine", s, "code", c, e[-300:])
        for x in w:
            x = x.split("=" * 18)[0]; tops = re.findall(r"#0 (.*?) (\S+:\d+)", x)[:2]; k = " / ".join(f.split("(")[0][-70:] + " " + l for f, l in tops) or x[:200]
            if any(m in x for m in STD): continue
            if any(f.startswith("session(") or f.startswith("threadSt") for f, _ in tops): continue
            seen.setdefault(k, [0, s]); seen[k][0] += 1; open(out + "/%d.txt" % s, "a").write(x)
for k, v in sorted(seen.items(), key=lambda x: -x[1][0]): print("%d fois, graine %d : %s" % (v[0], v[1], k))
print("%d sessions, %d %s, %d endroits en alerte" % (done, toggled, "documents ouverts" if APP else "bascules d'écoute", len(seen)))
