#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A disk that leaves and comes back: EVERYTHING it held comes back by itself (M-PRJ-13, E-PRJ-04).

    objekat.app/Contents/MacOS/objekat --headless --api --no-recent --virtual-audio --socket=/tmp/v.sock
    ./scenario_volume_return.py /tmp/v.sock /path/to/scratch [--no-melodyne]

The whole project lies on a disk image (`hdiutil`): its folder, its sounds, its consolidated waves and movies. On it:
a sound alone; a sound under Melodyne, and another inside a group (left out, and said so, without Melodyne); instances of
a consolidated group, one of them reversed at another speed, one looping past the end of its wave; a video, its sound,
and a consolidated group that shows an image.

The mix and six images are read before the disk leaves, then after it is back: the same, sample for sample (Melodyne,
whose own rendering moves by a few LSB: under -80 dBFS). Ejected at rest, pulled out by force at rest, pulled out while
playing, and gone while a project is opened. While it is away: silence, no image, no crash, a save is refused and
says so; once back, the project saves again. Then ⌘Z to the start and redo to the end give the same project.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, shutil, subprocess, sys, time
import numpy as np
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import volume_image
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
OUT = os.path.join(SCRATCH, "vr"); shutil.rmtree(OUT, ignore_errors=True); os.makedirs(OUT)
K = Checker(); check = K.check


def tone(path, seconds, freq):
    t = np.arange(int(seconds * SR)) / SR
    # Moving, so that a window taken from the wrong place is heard.
    x = 0.2 * np.sin(2 * np.pi * (freq * t + 6 * t * t)) * (0.6 + 0.4 * np.sin(2 * np.pi * 0.7 * t))
    raw = np.repeat((x * 32767).astype("<i2"), 2).tobytes()
    import wave
    with wave.open(path, "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(SR); w.writeframes(raw)
    return path


def until(fn, timeout=20.0):
    end = time.time() + timeout
    while time.time() < end:
        got = fn()
        if got:
            return got
        time.sleep(0.2)
    return None


image = volume_image.Image(OUT, "OBJTESTR%d" % os.getpid(), size="1g")
try:
    vol = image.attach()
    with ObjekatClient(SOCK, timeout=420) as c:
        S = c.send

        def idle():
            S("wait_idle", {"timeout_ms": 60000})

        def add(path, lane, start, dur=None, offset=None):
            o = S("object.add", {"path": path, "lane": lane, "start": start})["id"]
            if offset:
                S("object.set_source_offset", {"id": o, "offset": offset})
            if dur:
                S("object.set_duration", {"id": o, "duration": dur})
            return o

        def group(ids):
            return S("group.create", {"ids": ids})["id"]

        def make(gid):
            r = S("consolidate.make", {"id": gid})
            S("job.wait", {"id": r["job_id"], "timeout_ms": 90000}); idle()

        def instance(gid, start, lane):
            S("selection.set", {"ids": [gid]}); S("clipboard.copy")
            S("caret.set", {"lane": lane, "time": start})
            before = set(objects(c))
            S("clipboard.paste"); idle()
            return next(iter(set(objects(c)) - before))

        S("app.set_dialog_policy", {"policy": "assume_yes"})
        catalogue = S("plugin.list_available", {})["plugins"]
        mel = next((p for p in catalogue if p["format"] == "VST3" and "melodyne" in p["name"].lower()), None)
        if "--no-melodyne" in sys.argv:
            mel = None

        folder = os.path.join(vol, "project")
        proj = new_saved_project(c, folder)
        media = os.path.join(folder, "media"); os.makedirs(media)
        tones = [tone(os.path.join(media, "t%d.wav" % i), 6, f) for i, f in enumerate((220, 330, 440, 550, 660))]
        movie = shutil.copy(os.path.join(FX, "aac_mov.mov"), media)

        # --- the timeline, one kind of object per stretch so that a silence names its cause ----------------
        SPANS = {}
        plain = add(tones[0], 0, 0.0, 4.0, 1.0); SPANS["a sound"] = (0, 4)
        ara = []
        if mel:
            ara.append(add(tones[1], 1, 5.0, 4.0, 1.0)); SPANS["a sound under Melodyne"] = (5, 9)
            inside = add(tones[2], 2, 10.0, 4.0, 0.5); other = add(tones[3], 3, 10.5, 2.0)
            ara.append(inside); SPANS["Melodyne inside a group"] = (10, 14)
            for o in ara:
                S("plugin.add", {"host": o, "identifier": mel["identifier"], "format": "VST3"})
                S("object.ara.wait_analysis", {"id": o, "timeout_ms": 180000})
            group([inside, other])
        else:
            print("skip  Melodyne is not installed: nothing said of a sound under it")
        g = group([add(tones[3], 4, 15.0, 3.0, 1.0), add(tones[4], 5, 16.0, 2.5)])
        make(g); SPANS["a consolidated object"] = (15, 18.5)
        back = instance(g, 20.0, 6)
        S("object.set_speed", {"id": back, "ratio": 1.25}); S("object.set_reversed", {"id": back, "reversed": True})
        SPANS["an instance reversed, faster"] = (20, 22.5)
        ring = instance(g, 25.0, 6)
        S("object.set_loop", {"id": ring, "enabled": True}); S("object.set_duration", {"id": ring, "duration": 9.0})
        SPANS["an instance looping past its wave"] = (25, 34)
        r = S("video.import", {"path": movie, "lane": 8, "start": 35.0})
        if r.get("job_id"):
            S("job.wait", {"id": r["job_id"], "timeout_ms": 90000})
        idle()
        SPANS["the sound of a video"] = (35, 37)
        r = S("video.import", {"path": movie, "lane": 11, "start": 40.0})
        if r.get("job_id"):
            S("job.wait", {"id": r["job_id"], "timeout_ms": 90000})
        idle()
        late = [i for i, o in objects(c).items() if o["start"] >= 39.9 and not o["parent"]]
        vg = late[0] if len(late) == 1 and objects(c)[late[0]]["kind"] == "group" else group(late)
        make(vg); SPANS["a consolidated video, its sound"] = (40, 42)
        S("project.save"); idle()
        STILLS = (35.2, 35.9, 36.5, 40.2, 40.9, 41.5)
        END = 43.0

        def mix(tag):
            return export_mix(c, os.path.join(OUT, tag + ".wav"), 0.0, END)

        def stills(tag):
            return [still(c, t, os.path.join(OUT, "%s_%g.png" % (tag, t))) for t in STILLS]

        def shown():
            return [S("video.render_frame", {"time": t, "path": os.path.join(OUT, "x.png")}).get("decoded", 0) for t in STILLS]

        def doc():
            """Every value of the document, by its place in it."""
            out = {}

            def walk(v, at):
                if isinstance(v, dict):
                    for k in v: walk(v[k], at + "." + k)
                elif isinstance(v, list):
                    for i, x in enumerate(v): walk(x, "%s[%d]" % (at, i))
                else:
                    out[at] = v
            walk(S("project.get_state")["items"], "")
            return out

        def unlike(a, b):
            # Melodyne writes its archive anew at every reading, a few bytes apart for the same retouches.
            return [(k, str(a.get(k))[:60], str(b.get(k))[:60]) for k in sorted(set(a) | set(b)) if a.get(k) != b.get(k) and ".araSource.archive." not in k]

        def st():
            return S("debug.volume_eject_state", {"volume": vol})

        def offline():
            return [f["path"] for f in S("project.missing_files")["files"]]

        def came_back():
            return until(lambda: not offline() and not st()["released"] and not st()["pending_restore"])

        REF, PICS = mix("ref"), stills("ref")
        for name, (a, b) in SPANS.items():
            part = REF[int(a * SR):int(b * SR)]
            check("before: %s is heard" % name, float(np.abs(part).max()) > 0.05, np.abs(part).max())
        check("before: six images are shown", shown() == [1] * 6 or min(shown()) >= 1, shown())

        def same(tag):
            """The mix, stretch by stretch, and the images, against what they were before the disk left."""
            if ara:
                for o in ara:
                    S("object.ara.wait_analysis", {"id": o, "timeout_ms": 180000})
            x = mix(tag)
            check("%s: the same length" % tag, x.shape == REF.shape, (x.shape, REF.shape))
            for name, (a, b) in SPANS.items():
                gap = float(np.abs(x[int(a * SR):int(b * SR)] - REF[int(a * SR):int(b * SR)]).max())
                limit = 1e-4 if "Melodyne" in name else 2e-6
                check("%s: %s sounds the same" % (tag, name), gap <= limit, "difference %.2e" % gap)
            worst = [difference(p, q) for p, q in zip(PICS, stills(tag))]
            check("%s: the images are the same" % tag, all(m <= 1.5 and k <= 16 for m, k in worst), worst)

        def away(tag):
            check("%s: the app answers" % tag, S("transport.state") is not None)
            check("%s: every file of the disk is missed" % tag, until(lambda: len(offline()) >= 4), offline())
            check("%s: no file of the disk is held" % tag, until(lambda: st()["open_files"] == 0, 5) is not None, st()["open_files"])
            check("%s: no image is shown" % tag, max(shown()) == 0, shown())

        DOC, DIRTY = doc(), S("app.info").get("dirty")

        print("\n== ejected at rest")
        rc = image.detach()
        check("the eject is accepted", rc == 0, image.last_output)
        away("ejected")
        try:
            S("project.save"); saved = True
        except ObjekatError as e:
            saved, why = False, str(e)
        check("a save while the disk is away is refused", not saved)
        check("...and nothing is written at the empty mount point", not os.path.exists(proj))
        image.attach()
        check("it all comes back", came_back(), (offline(), st()))
        same("back")
        check("nothing of the project changed", not unlike(doc(), DOC), unlike(doc(), DOC))
        if not ara:   # an archive written anew marks the project, as it does when a project opens
            check("the project is not marked modified", S("app.info").get("dirty") == DIRTY)
        S("project.save"); idle()
        check("it saves again, in its folder", json.load(open(proj)).get("items") is not None)

        print("\n== pulled out by force, at rest")
        image.detach(force=True); time.sleep(1.5)
        away("pulled")
        image.attach()
        check("it all comes back", came_back(), (offline(), st()))
        same("pulled")

        print("\n== pulled out while playing, back while it still plays")
        for where in (6.0, 26.0, 35.3):
            S("transport.seek", {"seconds": where}); S("transport.play"); time.sleep(0.7)
            image.detach(force=True); time.sleep(1.2)
            check("at %g s: the app answers" % where, S("transport.state") is not None)
            image.attach(); time.sleep(1.0)
            S("transport.stop")
            check("at %g s: it all comes back" % where, came_back(), (offline(), st()))
        same("played")

        print("\n== saved then opened while the disk is away")
        copy = os.path.join(OUT, "elsewhere.objekat")
        S("project.save"); idle()
        # The document read from the boot disk, its files on the image: absolute paths.
        S("project.save_as", {"path": copy}); idle()
        image.detach()
        # Saved again while the disk is away: the silent objects are written with all they carry, Melodyne's notes too.
        S("project.save"); idle()
        S("project.new"); S("project.open", {"path": copy}); idle()
        check("opened: every file of the disk is missed", len(offline()) >= 4, offline())
        check("opened: no image is shown", max(shown()) == 0, shown())
        image.attach()
        check("opened: it all comes back", came_back(), (offline(), st()))
        same("opened")

        print("\n== undo and redo across a departure")
        ids = objects(c)
        first = [i for i, o in ids.items() if not o["parent"]]
        base = doc()
        for k, i in enumerate(first):
            S("object.set_gain", {"ids": [i], "db": -3.0 - k}); idle()
            if k == 1:
                image.detach(); image.attach(); came_back()
        end = doc()
        for _ in first:
            S("edit.undo"); idle()
        check("undone to the start", not unlike(doc(), base), unlike(doc(), base))
        same("undone")
        for _ in first:
            S("edit.redo"); idle()
        check("redone to the end", not unlike(doc(), end), unlike(doc(), end))
finally:
    image.throw_away()

sys.exit(K.finish())
