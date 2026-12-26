#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The video export (MP4 in H.264 / H.265, MOV in ProRes): the mix and the composed picture, read back from the file.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/v.sock
    ./scenario_video_export.py /tmp/v.sock /path/to/scratch

  * mp4 is refused with no picture object, and by the export queue;
  * an export of 0..4 s gives a file with one H.264 picture of the first video's size and rate, an
    audio track, and the right length;
  * the file re-imported shows, at each instant t, the frame round(t x fps) (barcode read back:
    orientation, no black frame), and its pixels match `video.render_frame` of the project;
  * the impulse of the source comes back at 2.0 s in the re-imported file's sound;
  * a Glitch reaches the export;
  * H.265, the three qualities, the three ProRes, their sound (24 bits, sample for sample that of a WAV);
  * size and rate: chosen, or those of the first picture OF THE RANGE; another shape is fitted, black around;
  * a cancel leaves no file behind;
  * no window on the headless pid (checked by the caller).

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, sys, glob
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
OUT = os.path.join(SCRATCH, "vexport_out")
os.makedirs(OUT, exist_ok=True)
for f in glob.glob(os.path.join(OUT, "*")):
    os.remove(f)
STRONG = {"amount": 1.0, "rgbSplit": 1.0, "slices": 1.0, "scanlines": 1.0, "rate": 0.5}
FPS = 24


def gray(path):
    w, h, bpp, rows = read_png(path)
    return w, h, [[r[x * bpp] for x in range(w)] for r in rows]


def mean_diff(a, b, skip_top=0):
    wa, ha, ga = gray(a)
    wb, hb, gb = gray(b)
    if (wa, ha) != (wb, hb):
        return 999.0
    tot, n = 0, 0
    for y in range(skip_top, ha, 2):
        for x in range(0, wa, 2):
            tot += abs(ga[y][x] - gb[y][x]); n += 1
    return tot / max(1, n)


with ObjekatClient(SOCK) as c:
    S = c.send

    def idle():
        S("wait_idle", {"timeout_ms": 10000})

    def run_mp4(path, start, end, timeout_ms=180000):
        job = S("export.run", {"path": path, "format": "mp4", "sample_rate": 48000,
                               "start": start, "end": end})
        return S("job.wait", {"id": job["job_id"], "timeout_ms": timeout_ms})

    def render(t, name):
        p = os.path.join(OUT, name)
        r = S("video.render_frame", {"time": t, "path": p, "width": 320, "height": 180})
        return p, r

    # (a) no picture: refused.
    new_saved_project(c, os.path.join(SCRATCH, "vexport_empty"), "empty")
    try:
        import wave
        wp = os.path.join(SCRATCH, "vexport_tone.wav")
        with wave.open(wp, "wb") as wf:
            wf.setnchannels(1); wf.setsampwidth(2); wf.setframerate(48000)
            wf.writeframes(b"\x00\x10" * 48000)
        S("object.add", {"path": wp, "start": 0.0, "lane": 0}); idle()
    except ObjekatError:
        pass
    try:
        S("export.run", {"path": os.path.join(OUT, "none.mp4"), "format": "mp4"}); refused = False
    except ObjekatError as e:
        refused = "picture" in str(e)
    check("mp4 with no picture object is refused", refused)
    check("...and writes nothing", not os.path.exists(os.path.join(OUT, "none.mp4")))

    # (b) a project with the 10 s / 24 fps / 320x180 fixture at 0.
    PROJ = new_saved_project(c, os.path.join(SCRATCH, "vexport_proj"), "src")
    r = S("video.import", {"path": os.path.join(FX, "aac_mp4.mp4"), "start": 0.0, "lane": 0}); idle()
    grp, pic = r["id"], r["picture_id"]
    S("project.save")

    # (f) the queue refuses a video format.
    try:
        S("export.queue.add", {"path": os.path.join(OUT, "q.mp4"), "format": "mp4"}); qref = False
    except ObjekatError:
        qref = True
    check("the export queue refuses mp4", qref)

    out1 = os.path.join(OUT, "a.mp4")
    res = run_mp4(out1, 0.0, 4.0)
    check("export 0..4 s finishes", res.get("state") == "done", str(res)[:300])
    check("the file exists", os.path.exists(out1))
    leftovers = [f for f in os.listdir(OUT) if f.startswith(".objekat-export") or f.endswith(".wav")]
    check("no intermediate wave left beside it", not leftovers, str(leftovers))

    # (c) the file's own description.
    pr = S("video.probe", {"path": out1})
    check("probe: a video", pr.get("kind") == "video", str(pr)[:300])
    check("probe: 320x180", (pr.get("width"), pr.get("height")) == (320, 180), str(pr)[:200])
    check("probe: 24 fps", abs(pr.get("fps", 0) - FPS) < 0.1, str(pr.get("fps")))
    check("probe: H.264", "264" in str(pr.get("video_codec", "")).lower() or "avc" in str(pr.get("video_codec", "")).lower(),
          str(pr.get("video_codec")))
    check("probe: picture lasts 4 s", abs(pr.get("picture_duration", 0) - 4.0) < 0.06, str(pr.get("picture_duration")))
    tr = pr.get("audio_tracks", [])
    check("probe: one audio track", len(tr) == 1, str(tr))
    if tr:
        check("probe: audio is AAC 48 kHz", "aac" in tr[0]["codec"].lower() and abs(tr[0]["sample_rate"] - 48000) < 1,
              str(tr[0]))
        check("probe: audio lasts ~4 s", abs(tr[0]["duration"] - 4.0) < 0.1, str(tr[0]["duration"]))

    # Reference stills of the source project.
    times = [0.0, 0.5, 1.0, 2.0, 3.25, 3.9]
    refs = {}
    for t in times:
        refs[t] = render(t, "src_%.2f.png" % t)[0]

    # (d) re-import the export into a fresh project and read it back.
    new_saved_project(c, os.path.join(SCRATCH, "vexport_back"), "back")
    S("video.import", {"path": out1, "start": 0.0, "lane": 0}); idle()
    for t in times:
        p, rr = render(t, "back_%.2f.png" % t)
        code = barcode_of_png(p) if rr.get("decoded", 0) > 0 else None
        want = int(t * FPS + 1e-6)   # the frame on screen at t: frame n lasts [n/fps, (n+1)/fps)
        check("exported frame at %.2f s is frame %d (not black, upright)" % (t, want), code == want,
              "got %s" % code)
        d = mean_diff(p, refs[t], skip_top=20)
        check("exported pixels at %.2f s match render_frame (mean diff %.2f)" % (t, d), d < 6.0)
    x = export_mix(c, os.path.join(OUT, "back.wav"), 0, 4)
    imp = impulses(x)
    check("the impulse comes back at 2.0 s in the export's sound",
          len(imp) == 1 and abs(imp[0][0] / SR - 2.0) < 0.005, str([(round(i / SR, 4), round(p, 3)) for i, p in imp]))

    # (e) a Glitch reaches the export.
    S("project.open", {"path": PROJ}); idle()
    dry3, _ = render(3.0, "dry3.png")
    S("video.effect.add", {"id": pic, "values": STRONG}); idle()
    gref, _ = render(3.0, "glitch_ref.png")
    out2 = os.path.join(OUT, "glitch.mp4")
    res = run_mp4(out2, 3.0, 3.5)
    check("glitched export finishes", res.get("state") == "done", str(res)[:300])
    new_saved_project(c, os.path.join(SCRATCH, "vexport_back2"), "back2")
    S("video.import", {"path": out2, "start": 0.0, "lane": 0}); idle()
    gp, _ = render(0.0, "glitch_back.png")
    dg_ref, dg_dry = mean_diff(gp, gref), mean_diff(gp, dry3)
    check("glitched export's first frame is close to the glitched render (diff %.2f)" % dg_ref, dg_ref < 12.0)
    check("...and closer to it than to the dry frame (%.2f < %.2f)" % (dg_ref, dg_dry), dg_ref < dg_dry)

    # (h) formats and qualities (M-EXP-01, I-VID-12).
    S("project.open", {"path": PROJ}); idle()

    def run(name, fmt, start=0.0, end=2.0, **more):
        path = os.path.join(OUT, name)
        job = S("export.run", dict({"path": path, "format": fmt, "sample_rate": 48000, "start": start, "end": end}, **more))
        r = S("job.wait", {"id": job["job_id"], "timeout_ms": 180000})
        ok = r.get("state") == "done" and os.path.exists(path)
        check("%s is written" % name, ok, str(r)[:300])
        return path, (S("video.probe", {"path": path}) if ok else {}), job

    size = {}
    for codec in ("h264", "h265"):
        for q in ("light", "high"):
            path, pr, _ = run("%s_%s.mp4" % (codec, q), "mp4", video_codec=codec, video_quality=q)
            size[codec, q] = os.path.getsize(path)
            got = str(pr.get("video_codec", "")).lower()
            check("... in %s, with an AAC sound" % codec,
                  any(k in got for k in (("264", "avc") if codec == "h264" else ("265", "hevc", "hvc", "hev")))
                  and "aac" in pr["audio_tracks"][0]["codec"].lower(), str(pr)[:300])
    def bits(path):
        w = path + ".aiff"
        import subprocess
        subprocess.check_call(["/usr/bin/afconvert", "-f", "AIFF", "-d", "BEI24", path, w])
        import aifc
        with aifc.open(w, "rb") as f:
            return f.getframerate(), f.getnchannels(), f.getsampwidth(), f.readframes(f.getnframes())
    ref = os.path.join(OUT, "ref.wav")
    job = S("export.run", {"path": ref, "format": "wav", "sample_rate": 96000, "dithering": False, "start": 0.5, "end": 2.5})
    S("job.wait", {"id": job["job_id"], "timeout_ms": 60000})
    for flavour, tag in (("lt", "apcs"), ("422", "apcn"), ("hq", "apch")):
        path, pr, _ = run("prores_%s.mov" % flavour, "mov", start=0.5, end=2.5, prores=flavour, sample_rate=96000, dithering=False)
        size["prores", flavour] = os.path.getsize(path)
        check("... in ProRes %s" % flavour, tag in str(pr.get("video_codec", "")).lower() or "prores" in str(pr.get("video_codec", "")).lower(),
              str(pr.get("video_codec")))
        a, b = bits(path), bits(ref)
        check("... its sound is the WAV's, 24 bits, sample for sample", a[:3] == (96000, 2, 3) and a[3] == b[3] and any(a[3]),
              "%s %d / %s %d" % (a[:3], len(a[3]), b[:3], len(b[3])))
    check("light < high, LT < 422 < HQ", size["h264", "light"] <= size["h264", "high"]
          and size["prores", "lt"] < size["prores", "422"] < size["prores", "hq"], str(size))
    p_ref, _ = render(1.0, "mov_ref.png")
    path, _, _ = run("prores_back.mov", "mov", start=1.0, end=1.5)

    # (i) size and rate (I-VID-08).
    path2, pr, job = run("square.mp4", "mp4", start=1.0, end=1.5, width=360, height=361, fps=30)
    check("the size and rate asked for, made even", (pr.get("width"), pr.get("height")) == (360, 360) and abs(pr.get("fps", 0) - 30) < 0.1, str(pr)[:200])
    check("... and the odd side is said", "height" in str(job.get("limited", "")), str(job)[:200])
    new_saved_project(c, os.path.join(SCRATCH, "vexport_two"), "two")
    S("video.import", {"path": os.path.join(FX, "aac_mp4.mp4"), "start": 0.0, "lane": 0}); idle()
    S("video.import", {"path": path2, "start": 20.0, "lane": 0}); idle()
    _, pr, _ = run("late.mp4", "mp4", start=18.0, end=20.4)
    check("by default, those of the first picture of the RANGE", (pr.get("width"), pr.get("height")) == (360, 360) and abs(pr.get("fps", 0) - 30) < 0.1, str(pr)[:200])
    p = os.path.join(OUT, "square.png")
    S("video.render_frame", {"time": 20.2, "path": p, "width": 360, "height": 360})
    w, h, g = gray(p)
    band, inside = max(g[20]), max(max(r) for r in g[100:260])
    check("another shape is fitted, black above and below", band < 8 and max(g[340]) < 8 and inside > 60, "%d %d" % (band, inside))
    new_saved_project(c, os.path.join(SCRATCH, "vexport_back3"), "back3")
    S("video.import", {"path": path, "start": 0.0, "lane": 0}); idle()
    p, _ = render(0.0, "mov_back.png")
    dm = mean_diff(p, p_ref, skip_top=20)
    check("a ProRes frame reads back as render_frame shows it (mean diff %.2f)" % dm, dm < 6.0)
    for bad in ({"format": "wav", "width": 100, "height": 100}, {"format": "mov", "video_codec": "h265"},
                {"format": "mp4", "video_quality": "best"}, {"format": "mp4", "width": 100}):
        try:
            S("export.run", dict(bad, path=os.path.join(OUT, "bad"), start=0, end=0.4)); no = False
        except ObjekatError as e:
            no = "bad_params" in str(e)
        check("refused: %s" % bad, no)

    # (g) cancel: a long export, cancelled, leaves nothing.
    new_saved_project(c, os.path.join(SCRATCH, "vexport_long"), "long")
    S("video.import", {"path": os.path.join(FX, "long30.mov"), "start": 0.0, "lane": 0}); idle()
    out3 = os.path.join(OUT, "long.mp4")
    job = S("export.run", {"path": out3, "format": "mp4", "sample_rate": 48000, "start": 0, "end": 150})
    import time
    phase = None
    for _ in range(600):
        st = S("export.status")
        phase = (st.get("job") or st).get("phase")
        if phase == "video":
            break
        time.sleep(0.05)
    check("the long export reaches the video phase", phase == "video", str(phase))
    time.sleep(0.3)
    S("export.cancel")
    res = S("job.wait", {"id": job["job_id"], "timeout_ms": 30000})
    rr = res.get("result") or {}
    check("the cancelled export ends cancelled", rr.get("phase") == "failed"
          and any(w in str(rr.get("error", "")).lower() for w in ("cancel", "annul")), str(res)[:400])
    time.sleep(0.3)
    left = [f for f in os.listdir(OUT) if f.startswith("long") or f.startswith(".objekat-export")]
    check("a cancel leaves no file behind", not left, str(left))

sys.exit(K.finish())
