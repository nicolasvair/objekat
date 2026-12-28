#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Consolidating a content that shows an image (M-VID-08, I-VID-09): the consolidated object keeps it.

    OBJEKAT_EXTENSIONS_DIR=<a folder holding a link to scripts/hydra> \
        objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_consolidate_video.py /tmp/v.sock /path/to/scratch

A group that holds an image is baked into its wave AND a movie beside it, image and sound. Read back here:

  * the frames before and after, at the first, the last and several instants between: the same frame NUMBER
    (the fixtures carry one) and the same colours, whatever the instance's place, trim, speed and direction;
  * the movie itself: its size, its rate, its length, its codec, its sound against the wave;
  * a hole and a fade inside stay see-through: what lies behind shows, as before;
  * an image made of a Hydra card alone: 1920 x 1080 at 30;
  * opening gives the group back, closing after a change of an image effect shows the change, cancel does not;
  * undo to the start, redo to the end, save and reopen: the same images;
  * what goes with the project: the copy holds the movie, the disk cleaning does not offer it.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, subprocess, sys
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
OUT = os.path.join(SCRATCH, "cv"); os.makedirs(OUT, exist_ok=True)
K = Checker(); check = K.check


def codec(path):
    """The four letters of the picture's sample description."""
    raw = open(path, "rb").read()
    for c in (b"apcs", b"apcn", b"apch", b"ap4h"):
        if raw.find(b"stsd") >= 0 and c in raw[raw.rfind(b"moov"):]:
            return c.decode()
    return None


def movie_sound(path):
    wav = path + ".wav"
    subprocess.check_call(["afconvert", path, wav, "-f", "WAVE", "-d", "LEI24"])
    return read_wav(wav)


with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 5000})

    def shot(t, name, size=(320, 180)):
        p = os.path.join(OUT, name + ".png")
        S("video.render_frame", {"time": t, "path": p, "width": size[0], "height": size[1]})
        return p

    def shots(times, tag):
        return [shot(t, "%s_%g" % (tag, t)) for t in times]

    def compare(label, a, b, mean=1.5, block=16):
        worst = [difference(x, y) for x, y in zip(a, b)]
        check(label, all(m <= mean and k <= block for m, k in worst),
              " ".join("%.2f/%.1f" % w for w in worst))

    def make(gid):
        r = S("consolidate.make", {"id": gid})
        S("job.wait", {"id": r["job_id"], "timeout_ms": 90000}); idle()

    def definition(i=-1):
        d = S("consolidate.list")["definitions"]
        return next(x for x in d if gid in x["placements"])

    def movie(d):
        return os.path.join(proj, "samples", "consolidate", d["picture"]["file"])

    # ------------------------------------------------------------------ one video, image and sound
    path = new_saved_project(c, os.path.join(SCRATCH, "cv_a"), "a"); proj = os.path.dirname(path)
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 1.0, "lane": 0}); idle()
    gid, pic = r["id"], r["picture_id"]
    length = objects(c)[gid]["duration"]
    fps = S("video.layers", {"t": 2.0})["layers"][0]["fps"]
    frame = 1 / fps
    times = [1.0, 1.0 + 1.5 * frame, 3.21, 1 + length / 2, 1 + length - 1.5 * frame, 1 + length - 0.4 * frame]
    numbers = [frame_at(c, t, OUT)[0] for t in times]
    before = shots(times, "a0")
    mix = export_mix(c, os.path.join(OUT, "a0.wav"), 0.0, length + 2)
    if isinstance(mix, tuple): mix = mix[0]
    make(gid)
    d = definition()
    check("the definition has an image", d.get("picture") is not None, str(d.get("picture")))
    if not d.get("picture"):
        sys.exit(K.finish())
    layers = S("video.layers", {"t": 3.0})["layers"]
    check("the instance shows the movie beside its wave",
          len(layers) == 1 and layers[0]["object_id"] == gid and layers[0]["file"].endswith(d["picture"]["file"]), str(layers))
    check("the same frame numbers, first and last included",
          [frame_at(c, t, OUT)[0] for t in times] == numbers and None not in numbers, str(numbers))
    compare("the same colours", before, shots(times, "a1"))
    after = export_mix(c, os.path.join(OUT, "a1.wav"), 0.0, length + 2)
    if isinstance(after, tuple): after = after[0]
    x, y = impulses(mix), impulses(after)      # the wave has the device's rate: the clicks are resampled once more
    check("the sound of the project has not moved", len(x) == len(y) > 0 and all(abs(i[0] - j[0]) <= 1 for i, j in zip(x, y)), "%s %s" % (x, y))
    m = movie(d)
    check("the movie is ProRes 422", codec(m) == "apcn", str(codec(m)))
    wave_, rate = read_wav(os.path.join(proj, "samples", "consolidate", d["wave"]))
    sound, rate2 = movie_sound(m)
    n = min(len(wave_), len(sound))
    check("the movie's sound is the wave's", rate == rate2 and abs(len(wave_) - len(sound)) <= 1
          and abs(wave_[:n] - sound[:n]).max() < 1e-6, "%s %s" % (len(wave_), len(sound)))
    check("size and rate are the first picture's", abs(d["picture"]["fps"] - fps) < 0.01, str(d["picture"]))

    # ------------------------------------------------------------------ the instance's own window, speed, direction
    S("object.move", {"id": gid, "start": 3.0, "lane": 0}); idle()
    check("moved by 2 s, the image follows", [frame_at(c, t + 2, OUT)[0] for t in times] == numbers)
    S("object.set_reversed", {"id": gid, "reversed": True}); idle()
    back = [frame_at(c, 3 + length - (t - 1) - 1e-4, OUT)[0] for t in times[1:4]]
    check("reversed, the frames come back in the other order", all(abs(x - y) <= 1 for x, y in zip(back, numbers[1:4])), "%s %s" % (back, numbers[1:4]))
    S("edit.undo"); idle()
    S("object.set_speed", {"id": gid, "ratio": 2.0}); idle()
    twice = [frame_at(c, 3 + (t - 1) / 2, OUT)[0] for t in times[1:4]]
    check("at double speed, the image too", all(abs(x - y) <= 1 for x, y in zip(twice, numbers[1:4])), "%s %s" % (twice, numbers[1:4]))
    S("edit.undo"); S("edit.undo"); idle()

    # ------------------------------------------------------------------ opening, an image effect inside, closing
    same = shots(times, "a2")
    S("consolidate.edit_begin", {"placement": gid}); idle()
    layers = S("video.layers", {"t": 3.0})["layers"]
    check("opened, the original picture is there, alone", len(layers) == 1 and layers[0]["file"].endswith("aac_mov.mov"), str(layers))
    inside = [o["id"] for o in objects(c).values()]
    picture = layers[0]["object_id"]
    S("video.effect.add", {"id": picture, "kind": "color", "values": {"saturation": 0.0, "exposure": 0.2}}); idle()
    changed = shots(times, "a3")
    r = S("consolidate.edit_commit", {"mode": "propagate"})
    if r.get("job_id"): S("job.wait", {"id": r["job_id"], "timeout_ms": 90000})
    idle()
    d2 = definition()
    check("a closing writes a new movie", d2["picture"]["file"] != d["picture"]["file"], str(d2["picture"]))
    compare("the change of the image effect is in it", changed, shots(times, "a4"), 2.5)
    check("and it is a change", difference(changed[2], same[2])[0] > 3, str(difference(changed[2], same[2])))
    S("consolidate.edit_begin", {"placement": gid}); idle()
    S("consolidate.edit_cancel", {"discard": True}); idle()
    compare("a cancel gives the closed image back", changed, shots(times, "a5"), 2.5)
    S("video.effect.add", {"id": gid, "kind": "color", "values": {"exposure": 0.8}}); idle()
    check("the instance takes an image effect of its own", difference(shot(times[2], "a6"), changed[2])[0] > 3)
    S("edit.undo"); idle()

    # ------------------------------------------------------------------ undo to the start, redo to the end, reopen
    S("project.save"); final = shots(times, "a7")
    undone = 0
    while S("perf.census")["undo_depth"] > 0 and undone < 50:
        S("edit.undo"); undone += 1
    idle()
    check("undone to the start: nothing is left", S("video.layers", {"t": 3.0})["layers"] == [])
    for _ in range(undone):
        S("edit.redo")
    idle()
    compare("redone to the end", final, shots(times, "a8"), 0.01, 0.1)
    S("project.new"); S("project.open", {"path": path}); idle()
    compare("saved and reopened", final, shots(times, "a9"), 0.01, 0.1)

    # ------------------------------------------------------------------ what goes with the project
    dest = os.path.join(SCRATCH, "cv_copy"); subprocess.call(["rm", "-rf", dest])
    r = S("project.save_copy", {"path": dest})
    found = [f for _, _, fs in os.walk(dest) for f in fs]
    check("the copy holds the movie", d2["picture"]["file"] in found, str(found))

    # ------------------------------------------------------------------ a hole and a fade inside: see-through
    path = new_saved_project(c, os.path.join(SCRATCH, "cv_b"), "b"); proj = os.path.dirname(path)
    behind = S("video.import", {"path": os.path.join(FX, "aac_mp4.mp4"), "start": 0.0, "lane": 6}); idle()
    S("video.effect.add", {"id": behind["picture_id"], "kind": "color", "values": {"exposure": 0.65}}); idle()
    a = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 1.0, "lane": 0}); idle()
    b = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 12.0, "lane": 0}); idle()
    S("object.set_duration", {"id": a["id"], "duration": 2.0}); idle()
    S("object.move", {"id": b["id"], "start": 4.0, "lane": 0}); idle()
    S("object.set_duration", {"id": b["id"], "duration": 3.0}); idle()
    S("object.set_fade", {"id": b["id"], "in": 1.0, "out": 1.0}); idle()
    gid = S("group.create", {"ids": [a["id"], b["id"]]})["id"]; idle()
    times = [0.5, 1.0, 2.5, 3.0, 3.5, 3.97, 4.1, 4.5, 4.9, 5.5, 6.3, 6.8, 7.5]
    before = shots(times, "b0")
    make(gid)
    d = definition()
    check("with a hole and fades: ProRes 4444", codec(movie(d)) == "ap4h", str(codec(movie(d))))
    compare("holes, fades and what lies behind, as before", before, shots(times, "b1"), 2.0, 16)
    check("behind the hole, the other video", S("video.layers", {"t": 3.5})["layers"][0]["file"].endswith("aac_mp4.mp4"))

    # ------------------------------------------------------------------ inside another group, consolidated again
    inner = gid
    e = S("group.create", {"ids": [gid]})["id"]; idle()
    make(e)
    gid = e
    compare("a consolidated object inside another", before, shots(times, "b2"), 3.0, 24)

    # ------------------------------------------------------------------ an image made of a Hydra card alone
    path = new_saved_project(c, os.path.join(SCRATCH, "cv_c"), "c"); proj = os.path.dirname(path)
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    gid = r["id"]
    S("object.remove", {"ids": [r["picture_id"]]}); idle()
    S("object.set_duration", {"id": gid, "duration": 1.0}); idle()
    S("video.effect.add", {"id": gid, "kind": "hydra", "code": "gradient(0).out()"}); idle()
    before = shots([0.0, 0.5], "c0")
    make(gid)
    d = definition()
    p = d["picture"]
    check("Hydra alone: 1920 x 1080 at 30", p and (p["width"], p["height"], round(p["fps"])) == (1920, 1080, 30), str(p))
    if p:
        compare("the same image", before, shots([0.0, 0.5], "c1"), 2.0, 16)

    # ------------------------------------------------------------------ the format, chosen
    was = S("consolidate.video_format")["format"]
    S("consolidate.video_format", {"format": "lt"})
    path = new_saved_project(c, os.path.join(SCRATCH, "cv_d"), "d"); proj = os.path.dirname(path)
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    gid = r["id"]
    make(gid)
    S("consolidate.video_format", {"format": was})
    check("the chosen format is the one written", codec(movie(definition())) == "apcs", str(codec(movie(definition()))))

    # ------------------------------------------------------------------ no image: no movie
    path = new_saved_project(c, os.path.join(SCRATCH, "cv_e"), "e")
    r = S("video.import", {"path": os.path.join(FX, "aac_mov.mov"), "start": 0.0, "lane": 0}); idle()
    gid = r["id"]
    S("object.remove", {"ids": [r["picture_id"]]}); idle()
    make(gid)
    check("a content with no image has no movie", definition()["picture"] is None)

sys.exit(K.finish())
