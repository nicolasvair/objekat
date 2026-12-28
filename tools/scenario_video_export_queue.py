#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A video in the export queue (M-EXP-05): its image is frozen when it is added, the project stays free.

    ./scenario_video_export_queue.py /tmp/v.sock /path/to/scratch [seed]

ProRes writes the same bytes for the same pictures: the reference is the same export with nothing touched, and
the picture and the sound of the two files are compared byte for byte, with no dither.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, random, struct, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
SEED = int(sys.argv[3]) if len(sys.argv) > 3 else random.randrange(10 ** 6)
rng = random.Random(SEED)
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
OUT = os.path.join(SCRATCH, "vq"); subprocess.call(["rm", "-rf", OUT]); os.makedirs(OUT)
K = Checker(); check = K.check


def media(path):
    """What a movie holds, track by track, whatever the way the tracks are interleaved: {`vide`: bytes, `soun`: bytes}."""
    raw = open(path, "rb").read()

    def boxes(at, end):
        while at + 8 <= end:
            n, kind = struct.unpack(">I4s", raw[at:at + 8]); head = 8
            if n == 1: n = struct.unpack(">Q", raw[at + 8:at + 16])[0]; head = 16
            if n == 0: n = end - at
            yield kind, at + head, at + n
            at += n

    def find(at, end, *names):
        for kind, a, b in boxes(at, end):
            if kind == names[0]:
                if len(names) == 1: yield a, b
                else: yield from find(a, b, *names[1:])

    out = {}
    for a, b in find(0, len(raw), b"moov", b"trak"):
        h, _ = next(find(a, b, b"mdia", b"hdlr")); kind = raw[h + 8:h + 12].decode()
        t = {k: x for k, x, _ in boxes(*next(find(a, b, b"mdia", b"minf", b"stbl")))}
        u32 = lambda at, n: struct.unpack(">%dI" % n, raw[at:at + 4 * n])
        one, count = u32(t[b"stsz"] + 4, 2)
        sizes = [one] * count if one else u32(t[b"stsz"] + 12, count)
        if b"co64" in t: at = t[b"co64"]; n = u32(at + 4, 1)[0]; chunks = struct.unpack(">%dQ" % n, raw[at + 8:at + 8 + 8 * n])
        else: at = t[b"stco"]; n = u32(at + 4, 1)[0]; chunks = u32(at + 8, n)
        n = u32(t[b"stsc"] + 4, 1)[0]; runs = [u32(t[b"stsc"] + 8 + 12 * i, 3) for i in range(n)]
        got, s = [], 0
        for i, off in enumerate(chunks, 1):
            per = next(r[1] for r in reversed(runs) if r[0] <= i)
            size = sum(sizes[s:s + per]); s += per
            got.append(raw[off:off + size])
        out[kind] = b"".join(got)
    return out


with ObjekatClient(SOCK) as c:
    S = c.send
    idle = lambda: S("wait_idle", {"timeout_ms": 5000})
    out = lambda n: os.path.join(OUT, n)

    def item(i): return next((x for x in S("export.queue.list")["items"] if x["id"] == i), None)

    def ended(i, seconds=90):
        t0 = time.time()
        while time.time() - t0 < seconds:
            x = item(i)
            if x is None or x["state"] not in ("waiting", "pending", "running"): return x
            time.sleep(0.05)
        return item(i)

    def running(i, seconds=30):
        t0 = time.time()
        while time.time() - t0 < seconds:
            x = item(i)
            if x["state"] == "running" and x.get("phase", "video") == "video": return True
            if x["state"] not in ("waiting", "pending", "running"): return False
            time.sleep(0.02)
        return False

    def add(name, **k):
        return S("export.queue.add", dict({"path": out(name), "format": "mov", "start": 0.0, "end": 24.0, "dithering": False}, **k))

    # ---- a project that shows nothing
    new_saved_project(c, os.path.join(SCRATCH, "vq_p0"), "none")
    try: add("none.mov"); no = False
    except ObjekatError as e: no = "picture" in str(e)
    check("no image: the queue refuses a video", no)

    # ---- the project
    path = new_saved_project(c, os.path.join(SCRATCH, "vq_p1"), "one")
    a = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    S("video.import", {"path": os.path.join(FX, "long30.mov"), "start": 0.0, "lane": 8}); idle()
    b = S("video.import", {"path": os.path.join(FX, "aac_mp4.mp4"), "start": 4.0, "lane": 4}); idle()
    S("video.effect.add", {"id": b["picture_id"], "kind": "color", "values": {"exposure": 0.7}}); idle()
    S("object.set_fade", {"id": b["id"], "in": 1.0, "out": 0.5}); idle()
    S("project.save")

    ref = add("ref.mov"); r = ended(ref["id"] if "id" in ref else ref["item_id"])
    ID = lambda r: r["id"] if "id" in r else r["item_id"]
    check("a video goes through the queue", r["state"] == "done" and os.path.getsize(out("ref.mov")) > 0, str(r))
    truth = media(out("ref.mov"))
    r = ended(ID(add("again.mov")))
    check("two exports of the same project hold the same bytes", media(out("again.mov")) == truth, str({k: len(v) for k, v in truth.items()}))

    # ---- changed while it waits
    S("export.queue.pause"); q = ID(add("waited.mov"))
    S("object.remove", {"ids": [b["id"]]}); S("video.effect.add", {"id": a["picture_id"], "kind": "color", "values": {"saturation": 0.0}})
    S("project.set_tempo", {"bpm": 97}); idle()
    S("tab.new"); idle()
    S("export.queue.resume"); r = ended(q)
    check("changed and left while it waited: the project of before", r["state"] == "done" and media(out("waited.mov")) == truth, str(r))
    t = S("tab.list")["tabs"]; S("tab.select", {"id": t[0]["id"]}); idle()
    now = ended(ID(add("now.mov")))
    check("(the project did change)", media(out("now.mov")) != truth)
    while S("perf.census")["undo_depth"] and S("video.layers", {"t": 5.0})["layers"].__len__() < 2: S("edit.undo")
    S("project.new"); S("project.open", {"path": path}); idle()

    # ---- changed while it is being written, at random
    q = ID(add("live.mov")); check("the image is being written", running(q))
    done = []
    while item(q)["state"] == "running" and len(done) < 60:
        rows = [o for o in S("object.list", {"recursive": True})["objects"]]
        what = rng.choice(["move", "speed", "effect", "remove", "undo", "import", "tempo"])
        try:
            o = rng.choice(rows)["id"] if rows else None
            if what == "move" and o: S("object.move", {"id": o, "start": rng.uniform(0, 6), "lane": rng.randrange(8)})
            elif what == "speed" and o: S("object.set_speed", {"id": o, "ratio": rng.choice([0.5, 1, 2])})
            elif what == "effect" and o: S("video.effect.add", {"id": o, "kind": "color", "values": {"exposure": rng.uniform(0.2, 0.8)}})
            elif what == "remove" and o and rng.random() < 0.3: S("object.remove", {"ids": [o]})
            elif what == "undo": S("edit.undo")
            elif what == "import": S("video.import", {"path": os.path.join(FX, "silent.mp4"), "start": rng.uniform(0, 5), "lane": rng.randrange(8)})
            elif what == "tempo": S("project.set_tempo", {"bpm": rng.randrange(60, 180)})
            done.append(what)
        except ObjekatError: pass
    r = ended(q)
    check("seed %d, %d changes while it is written: the same bytes" % (SEED, len(done)), len(done) > 3 and r["state"] == "done" and media(out("live.mov")) == truth, "%s %s" % (done, r))
    S("project.new"); S("project.open", {"path": path}); idle()

    # ---- a video and a sound, put in the other order, the video cancelled
    S("export.queue.pause")
    v = ID(add("cut.mov")); w = ID(add("sound.wav", format="wav")); v2 = ID(add("last.mov"))
    S("export.queue.move", {"id": v2, "to": 0}); S("export.queue.move", {"id": v2, "to": 2})
    S("export.queue.resume")
    check("the video first", running(v)); S("export.queue.cancel_current")
    check("cancelled", ended(v)["state"] == "cancelled")
    check("the sound comes out all the same", ended(w)["state"] == "done" and os.path.getsize(out("sound.wav")) > 1000)
    check("and the video after it, whole", ended(v2)["state"] == "done" and media(out("last.mov")) == truth)
    check("nothing of the cancelled one is left", sorted(os.listdir(OUT)) == sorted(["ref.mov", "again.mov", "waited.mov", "now.mov", "live.mov", "sound.wav", "last.mov"]), str(sorted(os.listdir(OUT))))

    # ---- a batch of regions: one element, changed after the first one
    lane = S("marker_lane.create", {"name": "Takes"})["lane"]
    regs = [S("marker.add", {"lane": lane, "at": at, "duration": 2.0, "name": n})["marker"] for at, n in ((0.0, "One"), (4.0, "Two"))]
    where = lambda n: (os.makedirs(os.path.join(SCRATCH, n), exist_ok=True), subprocess.call("rm -f '%s'/*" % os.path.join(SCRATCH, n), shell=True), os.path.join(SCRATCH, n))[2]
    def regions(folder):
        return S("export.queue.add", {"scope": "regions", "regions": regs, "folder": folder, "format": "mov", "dithering": False, "name_template": "{region}"})
    r1 = regions(where("vq_r1")); check("two regions, two files, one element", len(r1["files"]) == 2 and ended(ID(r1))["state"] == "done", str(r1))
    S("export.queue.pause"); r2 = regions(where("vq_r2")); S("object.remove", {"ids": [b["id"]]}); S("export.queue.resume")
    ended(ID(r2))
    check("the regions too show the project of before", [media(f) for f in r1["files"]] == [media(f) for f in r2["files"]])

    # ---- the frozen copies go back
    S("export.queue.clear"); check("no frozen copy is held", S("export.queue.list").get("snapshot_count", 0) == 0)
sys.exit(K.finish())
