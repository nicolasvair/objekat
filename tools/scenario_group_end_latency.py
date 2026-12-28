#!/usr/bin/env python3
"""The END of a group must survive the latency of what it holds — a scenario that asserts (engine patch 0067).

A child's plugin makes the content of its group come out late; the group used to cut at its own end without
counting that delay, so its last samples were lost (as many as the latency).

Every case is rendered twice: with no plugin, then with AUPeakLimiter (96 samples at 48 kHz, transparent at the
level used here) where the case says. The two must agree over the whole render, the last samples of each group
included, and nothing may sound before a group's start nor after its end. That holds for a child's SEND too: it
leaves its group by the bridge, and used to spill over by up to one block on each side of a cropped group.

    ./scenario_group_end_latency.py PATH/objekat.app [--keep DIR]

Launches its own headless instances, two at a time. `--keep` leaves the renders in DIR, to compare two builds.
Exit: 0 if every assertion passes, 1 otherwise.
"""

import os, random, shutil, signal, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient
from bridge_scenario_common import SR, _write24, read_wav

if len(sys.argv) not in (2, 4) or (len(sys.argv) == 4 and sys.argv[2] != "--keep"):
    print(__doc__)
    sys.exit(2)

BINARY = os.path.join(os.path.abspath(sys.argv[1]), "Contents/MacOS/objekat")
KEEP = os.path.abspath(sys.argv[3]) if len(sys.argv) == 4 else None
ROOT = os.path.realpath(tempfile.mkdtemp(prefix="objk-end-", dir="/tmp"))
LIMITER = "AudioUnit:Effects/aufx,lmtr,appl"
LATENCY = 96
START, LENGTH = 0.5, 1.0            # the groups' window, on whole samples
END = START + LENGTH
TOL = 10 ** (-90 / 20)              # the limiter is transparent, not bit for bit
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  " + str(detail)), flush=True)
    if not ok:
        fails.append(label)


def cases(cmd, fx):
    """Each case builds its project and returns the windows (seconds) outside which the render is silent."""
    def noise(lane=0, start=0.0, duration=3.0):
        return cmd("object.add", path=ROOT + "/noise.wav", lane=lane, start=start, duration=duration)["id"]

    def group(*ids, trim=True, start=START, duration=LENGTH):
        g = cmd("group.create", ids=list(ids))["id"]
        if trim:
            cmd("object.trim", id=g, start=start, duration=duration)
        return g

    def child():
        i = noise(); fx(i); group(i)
        return [(START, END)]

    def two_children():
        i = noise(); fx(i); group(i, noise(1))
        return [(START, END)]

    def stacked():
        i = noise(); fx(i); fx(i); fx(i); group(i)
        return [(START, END)]

    def child_and_group():
        i = noise(); fx(i); fx(group(i))
        return [(START, END)]

    def on_the_group():
        fx(group(noise()))
        return [(START, END)]

    def nested_outer_cuts():
        i = noise(); fx(i); group(group(i, trim=False), noise(2))
        return [(START, END)]

    def nested_inner_cuts():
        i = noise(); fx(i); group(group(i), trim=False)
        return [(START, END)]

    def back_to_back():
        i = noise(); fx(i); group(i)
        j = noise(0, END, 2.0); fx(j); group(j, start=END, duration=.5)
        return [(START, END + .5)]

    def next_to_a_plain_object():
        i = noise(); fx(i); group(i); noise(0, END, .5)
        return [(START, END + .5)]

    def sent_to_an_aux():
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); fx(i); g = group(i)
        cmd("send.create", id=g, aux=a, position="post_fader"); cmd("send.set_level", id=g, aux=a, db=-6.0)
        return [(START, END)]

    def childs_send_with_a_latent_plugin(aligned=False, wrap=False):    # the latency is in the SEND's own chain
        length = 1.0 if not aligned else 137 * 512 / SR - START     # the group ends with a block, or not
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); cmd("send.create", id=i, aux=a, position="post_fader"); cmd("send.set_level", id=i, aux=a, db=0.0)
        fx(next(s["chain_host"] for s in cmd("send.list", id=i)["sends"] if s["aux"] == a))
        g = group(i, duration=length)
        if wrap:
            group(g, trim=False)
        return [(START, START + length)]

    def childs_latent_send_block_end():
        return childs_send_with_a_latent_plugin(aligned=True)

    def childs_latent_send_nested():
        return childs_send_with_a_latent_plugin(aligned=True, wrap=True)

    def childs_latent_send_in_a_loop():     # the end of each pass comes out after the head went back
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); cmd("send.create", id=i, aux=a, position="post_fader"); cmd("send.set_level", id=i, aux=a, db=0.0)
        fx(next(s["chain_host"] for s in cmd("send.list", id=i)["sends"] if s["aux"] == a))
        g = group(group(i, duration=0.5), trim=False)
        cmd("object.set_loop", id=g, enabled=True); cmd("object.set_duration", id=g, duration=1.75)
        return [(START, START + 1.75)]

    def childs_latent_send_two_groups_down_in_a_loop():    # the group that cuts does not see the loop itself
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); cmd("send.create", id=i, aux=a, position="post_fader"); cmd("send.set_level", id=i, aux=a, db=0.0)
        fx(next(s["chain_host"] for s in cmd("send.list", id=i)["sends"] if s["aux"] == a))
        g = group(group(group(i, duration=0.5), trim=False), trim=False)
        cmd("object.set_loop", id=g, enabled=True); cmd("object.set_duration", id=g, duration=1.75)
        return [(START, START + 1.75)]

    def childs_plain_send_next_to_latency():
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); cmd("send.create", id=i, aux=a, position="pre_fader"); cmd("send.set_level", id=i, aux=a, db=0.0)
        j = noise(1); fx(j); group(i, j)
        return [(START, END)]

    def childs_send_in_a_latent_group():    # the group's own chain makes its content play ahead of the clock
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); cmd("send.create", id=i, aux=a, position="post_fader"); cmd("send.set_level", id=i, aux=a, db=0.0)
        fx(group(i))
        return [(START, END)]

    def childs_send_in_nested_latent_groups():
        a = cmd("aux.create", start=0.0, end=3.0, lane=5)["id"]
        i = noise(); cmd("send.create", id=i, aux=a, position="post_fader"); cmd("send.set_level", id=i, aux=a, db=0.0)
        g = group(i); fx(g); fx(group(g, trim=False))
        return [(START, END)]

    def looped():       # the pattern fills its period: its joints are not what is tested, @see KNOWN
        i = noise(duration=1.0); fx(i); g = group(i, trim=False)
        cmd("object.set_loop", id=g, enabled=True); cmd("object.set_duration", id=g, duration=1.75)
        return [(0.0, 1.75)]

    return [child, two_children, stacked, child_and_group, on_the_group, nested_outer_cuts, nested_inner_cuts,
            back_to_back, next_to_a_plain_object, sent_to_an_aux, childs_send_with_a_latent_plugin,
            childs_latent_send_block_end, childs_latent_send_nested, childs_latent_send_in_a_loop,
            childs_latent_send_two_groups_down_in_a_loop,
            childs_plain_send_next_to_latency, childs_send_in_a_latent_group,
            childs_send_in_nested_latent_groups, looped]


# At a loop's joint, the end of the PERIOD still loses the latency of a child (its own window reads the clock
# without the wrap): known, not this patch's. The joint is left out of the comparison, never the group's end.
KNOWN = {"looped": [(1.0 - LATENCY / SR, 1.0)]}


def renders(latent):
    """Every case, by the two kinds of export → {(case, kind): (samples, windows)}. A fresh instance."""
    out, name = {}, "latency" if latent else "plain"
    sock, log = os.path.join(ROOT, name + ".sock"), open(os.path.join(ROOT, name + ".log"), "w")
    p = subprocess.Popen([BINARY, "--headless", "--api", "--no-audio", "--no-recent", "--language=en", "--socket=" + sock],
                         stdout=log, stderr=subprocess.STDOUT, env=dict(os.environ, LLVM_PROFILE_FILE="/dev/null"))
    try:
        t = time.time()
        while not os.path.exists(sock):
            if time.time() - t > 90 or p.poll() is not None:
                raise RuntimeError("the app does not start")
            time.sleep(.1)
        time.sleep(.3)
        c = ObjekatClient(sock, timeout=120)
        c.connect()
        cmd = lambda command, **q: c.send(command, q or None)

        def fx(host):
            if latent:
                cmd("plugin.add", host=host, identifier=LIMITER, format="AudioUnit")

        for case in cases(cmd, fx):
            cmd("project.new")
            folder = os.path.join(ROOT, "%s_%s" % (name, case.__name__))
            os.makedirs(folder)
            cmd("project.save_as", path=folder + "/p.objekat")
            windows = case()
            cmd("wait_idle", timeout_ms=30000)
            for kind in ("direct", "background"):
                path = os.path.join(ROOT, "%s-%s-%s.wav" % (case.__name__, kind, name))
                job = cmd("export.run", path=path, format="wav", sample_rate=SR, bit_depth=24, dithering=False,
                          start=0.0, end=2.5, background=kind == "background")
                done = cmd("job.wait", id=job["job_id"], timeout_ms=60000)
                if done.get("status") in ("failed", "error"):
                    raise RuntimeError(done)
                out[case.__name__, kind] = (read_wav(path)[0], windows)
    finally:
        p.send_signal(signal.SIGTERM)
        try:
            p.wait(8)
        except subprocess.TimeoutExpired:
            p.kill()
        log.close()
    return out


try:
    r = random.Random(1)
    _write24(ROOT + "/noise.wav", [.05 * r.uniform(-1, 1) for _ in range(3 * SR)])
    with ThreadPoolExecutor(2) as pool:
        plain, latent = pool.map(renders, (False, True))

    for (case, kind), (ref, windows) in plain.items():
        x, label = latent[case, kind][0], "%s, %s: " % (case, kind)
        inside = [False] * len(ref)
        for a, b in windows:
            for k in range(round(a * SR), min(round(b * SR), len(ref))):
                inside[k] = True
        for title, y in (("without latency", ref), ("with latency", x)):
            leak = [k for k, v in enumerate(y) if v and not inside[k]]
            check(label + "silent outside the group, " + title, len(y) == len(ref) and not leak, (len(leak), leak[:1], leak[-1:]))
        last = round(windows[-1][1] * SR)
        check(label + "the plain render sounds up to the end", any(abs(v) > .01 for v in ref[last - 20:last]))
        skip = [(round(a * SR), round(b * SR)) for a, b in KNOWN.get(case, [])]
        bad = [k for k, (u, v) in enumerate(zip(ref, x)) if abs(u - v) > TOL and not any(a <= k < b for a, b in skip)]
        # The attack of a limiter that starts in the middle of the noise is its own; the end must be exact.
        check(label + "the last samples are there", not [k for k in bad if k >= last - 4 * LATENCY],
              "%d differ, from %d before the end" % (len(bad), last - bad[0] if bad else 0))
        check(label + "the rest agrees", not [k for k in bad if k < last - 4 * LATENCY], (len(bad), bad[:1], bad[-1:]))
except Exception as e:
    check("the scenario runs to its end", False, repr(e))

if KEEP:
    os.makedirs(KEEP, exist_ok=True)
    for f in os.listdir(ROOT):
        if f.endswith(".wav") and f != "noise.wav":
            shutil.copy(os.path.join(ROOT, f), KEEP)
shutil.rmtree(ROOT, ignore_errors=True)
print("%d failure(s)" % len(fails))
sys.exit(1 if fails else 0)
