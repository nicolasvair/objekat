#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The movie of a consolidated object on the disk (M-VID-08): stopped halfway, cleaned, archived, nested.

    ./scenario_consolidate_video_files.py /tmp/v.sock /path/to/scratch

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, sys, time
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check


def files(path):
    d = os.path.join(os.path.dirname(path), "samples", "consolidate")
    return sorted(f for f in os.listdir(d) if f.endswith((".wav", ".mov", ".flac"))) if os.path.isdir(d) else []


with ObjekatClient(SOCK) as c:
    S = c.send
    idle = lambda: S("wait_idle", {"timeout_ms": 5000})

    def wait(r, ms=90000):
        if r.get("job_id"): return S("job.wait", {"id": r["job_id"], "timeout_ms": ms})

    def movie_import(start=0.0, lane=0, name="aac_mov.mov"):
        r = S("video.import", {"path": os.path.join(FX, name), "start": start, "lane": lane}); idle(); return r

    # ---- the content changes while the image is being written: nothing is left behind
    path = new_saved_project(c, os.path.join(SCRATCH, "cvf_a"), "a")
    r = movie_import()
    S("object.set_loop", {"id": r["id"], "enabled": True}) ; idle()
    S("object.set_duration", {"id": r["id"], "duration": 240.0}); idle()
    before = {o["id"]: o for o in S("object.list")["objects"]}
    job = S("consolidate.make", {"id": r["id"]})
    t0 = time.time(); seen = False
    while time.time() - t0 < 60 and not seen:
        seen = any(f.endswith(".mov") for f in files(path)); time.sleep(0.02)
    check("the image is being written", seen, str(files(path)))
    S("video.effect.add", {"id": r["id"], "kind": "color", "values": {"exposure": 0.7}})
    try: wait(job)
    except Exception as e: print("   job:", str(e)[:120])
    idle(); time.sleep(1.0)
    check("stopped: no definition", S("consolidate.list")["count"] == 0)
    check("stopped: no file left", files(path) == [], str(files(path)))
    check("stopped: the group is as it was", set(before) == {o["id"] for o in S("object.list")["objects"]})

    # ---- a nested one: a change inside goes up to the outer movie
    path = new_saved_project(c, os.path.join(SCRATCH, "cvf_b"), "b")
    r = movie_import(1.0)
    S("object.set_duration", {"id": r["id"], "duration": 2.0}); idle()
    wait(S("consolidate.make", {"id": r["id"]})); idle()
    outer = S("group.create", {"ids": [r["id"]]})["id"]; idle()
    wait(S("consolidate.make", {"id": outer})); idle()
    shot = lambda n: still(c, 2.0, os.path.join(SCRATCH, n))
    first = shot("n0.png")
    S("consolidate.edit_begin", {"placement": outer}); idle()
    inner = [o["id"] for o in S("object.list", {"recursive": True})["objects"] if o.get("definition") and o["id"] != outer]
    check("opened, the inner one is there", len(inner) >= 1, str(S("object.list", {"recursive": True}))[:400])
    S("consolidate.edit_begin", {"placement": inner[-1]}); idle()
    layer = S("video.layers", {"t": 2.0})["layers"][0]
    S("video.effect.add", {"id": layer["object_id"], "kind": "color", "values": {"exposure": 0.75}}); idle()
    wait(S("consolidate.edit_commit", {"mode": "propagate"})); idle()
    wait(S("consolidate.edit_commit", {"mode": "propagate"})); idle()
    check("the change went up two levels", difference(shot("n1.png"), first)[0] > 3, str(difference(shot("n1.png"), first)))
    check("read from the outer movie", S("video.layers", {"t": 2.0})["layers"][0]["object_id"] == outer)

    # ---- cleaning takes the old movies with their waves, never the ones read
    S("project.save")
    S("project.new"); S("project.open", {"path": path}); idle()
    read = {d["picture"]["file"] for d in S("consolidate.list")["definitions"] if d.get("picture")}
    held = files(path)
    r = S("project.clean_unused", {"scope": "folder"})
    listed = str(r)
    old = [f for f in held if f.endswith(".mov") and f not in read]
    check("the movies read are kept", read and not any(f in listed.split("rejected")[0] for f in read), listed[:600])
    check("the old movies are offered", old and all(f in listed for f in old), "%s in %s" % (old, listed[:600]))

    # ---- archived in FLAC: the image is still found
    r = S("project.convert_to_flac", {"dry_run": False}); idle()
    print("   flac:", str(r)[:300])
    check("after FLAC, the same image", difference(shot("n2.png"), shot("n1.png"))[0] < 0.01)
    S("project.save"); S("project.new"); S("project.open", {"path": path}); idle()
    check("reopened, the same image", difference(shot("n3.png"), shot("n2.png"))[0] < 0.01)

    # ---- a picture alone, with no sound
    path = new_saved_project(c, os.path.join(SCRATCH, "cvf_c"), "c")
    r = movie_import(name="silent.mp4"); lone = r.get("picture_id") or r["id"]
    ref = shot("p0.png")
    try:
        wait(S("consolidate.make", {"id": lone})); idle()
        d = S("consolidate.list")["definitions"]
        check("a picture alone: its image is kept", len(d) == 1 and d[0].get("picture") and difference(shot("p1.png"), ref)[0] < 2, str(d))
    except Exception as e:
        check("a picture alone: refused, untouched", difference(shot("p1.png"), ref)[0] < 0.01, str(e)); print("   refused:", str(e)[:200])

sys.exit(K.finish())
