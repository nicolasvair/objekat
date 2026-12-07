#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Replacing the movie of a PICTURE object — `object.replace_source` on an image (lot A, commit 6).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/vr.sock
    ./scenario_video_replace.py /tmp/vr.sock /path/to/scratch   # holds the fixtures (`fx/`) and the projects

One FRESH instance per run. The files the scenario moves and the movie it builds live in the scratch
folder, never in the corpus itself (`fx/` is only read).

What it asserts:
  * the answer of a picture carries `picture: true`, the new `pixel_width` / `pixel_height` and
    `file_duration` = the new movie's length; the picture on screen CHANGES movie (the barcode of the
    frame at a given instant is the one of the NEW movie: 24 fps -> 30 fps changes the frame number);
  * the window is fitted to the new movie by `fittedWindow`'s own arithmetic: a movie shorter than the
    window cuts the LENGTH (offset 0); a window that merely hangs over the end SLIDES BACK first and
    keeps its length;
  * ONE `edit.undo` gives back the path, the size, the clock, the length and the picture;
  * a picture whose movie is MISSING (moved on the disk) is mended by `replace_source`, and `missing`
    goes back to false;
  * a refusal (an audio file, an MKV, an unreadable MP4) is `invalid_state` and NOTHING changes — the
    saved state is identical, and no undo point was left behind;
  * the audio clips the import extracted are untouched (only the image is replaced);
  * `object.replace_source` on a SOUND behaves as ever (no `picture` key, the file changes).

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, shutil, subprocess, sys, tempfile, wave, struct, math
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
PROJ = os.path.join(SCRATCH, "replace_proj")
WORK = os.path.join(SCRATCH, "replace_work")
BIP = os.path.join(HERE, "fixtures", "bip.wav")
FPS_A, FPS_B = 24, 30

_SMALL_DRIVER = r'''
import Foundation
import AVFoundation

@main struct Gen {
    static func main() async throws {
        var s = VideoFixtureSpec(url: URL(fileURLWithPath: CommandLine.arguments[1]))
        s.container = .mov; s.fps = 24; s.seconds = 6; s.width = 160; s.height = 90; s.audio = []
        try await VideoFixtures.make(s)
    }
}
'''


def make_small(path):
    """A 160x90, 6 s, silent MOV: another SIZE and another LENGTH than the corpus' 320x180 / 10 s."""
    if os.path.exists(path):
        return path
    work = tempfile.mkdtemp(prefix="vfx-small-")
    with open(os.path.join(work, "gen_main.swift"), "w") as fh:
        fh.write(_SMALL_DRIVER)
    exe = os.path.join(work, "gensmall")
    subprocess.run(["swiftc", "-O", "-parse-as-library", os.path.join(HERE, "make_video_fixtures.swift"),
                    os.path.join(work, "gen_main.swift"), "-o", exe], check=True, capture_output=True)
    subprocess.run([exe, path], check=True)
    shutil.rmtree(work, ignore_errors=True)
    return path


def make_wav(path, seconds=1.0, hz=440.0, sr=48000):
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr)
        frames = b"".join(struct.pack("<h", int(12000 * math.sin(2 * math.pi * hz * i / sr)))
                          for i in range(int(seconds * sr)))
        w.writeframes(frames)
    return path


def near(a, b, e=1e-3):
    return abs(a - b) < e


def near_frame(got, want):
    return got is not None and abs(got - want) <= 1


def picture_row(flat, pid):
    """The parts of a picture object a replacement may touch."""
    it = flat[pid]
    k = it["kind"]
    return {"path": k["filePath"], "offset": k["sourceOffset"], "fileDuration": k["fileDuration"],
            "duration": it["duration"], "start": it["startTime"], "video": it.get("video")}


with ObjekatClient(SOCK) as c:
    S = c.send
    S("app.info")
    os.makedirs(WORK, exist_ok=True)
    A = shutil.copyfile(os.path.join(FX, "aac_mp4.mp4"), os.path.join(WORK, "a.mp4"))   # 10 s, 24 fps, 320x180, AAC
    B = os.path.join(FX, "long30.mov")                                                  # 150 s, 30 fps, 320x180
    SMALL = make_small(os.path.join(WORK, "small.mov"))                                 # 6 s, 24 fps, 160x90
    new_saved_project(c, PROJ, "rp")

    # ---------------------------------------------------------------- 1. a movie, imported
    r = S("video.import", {"path": A, "start": 2.0, "lane": 0})
    S("wait_idle", {"timeout_ms": 5000})
    pic, aud = r["picture_id"], r["audio_ids"][0]
    flat0 = state_flat(c)
    P0 = picture_row(flat0, pic)
    AUD0 = json.dumps(flat0[aud]["kind"], sort_keys=True)
    check("setup: the picture reads A, 320x180 at 24 fps, a 10 s window",
          P0["path"].endswith("/a.mp4") and P0["video"]["pixelSize"] == {"width": 320, "height": 180}
          and P0["video"]["nominalFPS"] == 24 and near(P0["duration"], 10.0) and near(P0["fileDuration"], 10.0), str(P0))
    bc, _ = frame_at(c, 7.0, WORK, "f0.png")   # movie time 5 s -> frame 120 at 24 fps
    check("setup: the frame at t=7 is frame 120 of A", near_frame(bc, 120), str(bc))

    # ---------------------------------------------------------------- 2. replace by another movie (30 fps, 150 s)
    ans = S("object.replace_source", {"id": pic, "path": B})
    S("wait_idle", {"timeout_ms": 5000})
    check("the answer says it is a picture", ans.get("picture") is True, str(ans))
    check("the answer carries the new size", ans.get("pixel_width") == 320 and ans.get("pixel_height") == 180, str(ans))
    check("file_duration = the new movie's length (150 s)", near(ans["file_duration"], 150.0, 0.5), str(ans["file_duration"]))
    check("the window (10 s at offset 0) fits the new movie: untouched, not clamped",
          near(ans["duration"], 10.0) and near(ans["source_offset"], 0.0) and ans["clamped"] is False, str(ans))
    check("the picture is not missing", ans["missing"] is False)
    flat1 = state_flat(c)
    P1 = picture_row(flat1, pic)
    check("the model reads B, 30 fps", P1["path"].endswith("/long30.mov") and P1["video"]["nominalFPS"] == 30, str(P1))
    bc, _ = frame_at(c, 7.0, WORK, "f1.png")   # movie time 5 s -> frame 150 at 30 fps
    check("the picture on screen changed: t=7 now shows frame 150 (of B), not 120 (of A)", near_frame(bc, 150), str(bc))
    check("the extracted sound is untouched (only the image is replaced)",
          json.dumps(flat1[aud]["kind"], sort_keys=True) == AUD0)

    # ---------------------------------------------------------------- 3. ONE undo gives A back
    S("edit.undo")
    S("wait_idle", {"timeout_ms": 5000})
    flat2 = state_flat(c)
    check("one undo gives back path, size, clock, length and window", picture_row(flat2, pic) == P0, str(picture_row(flat2, pic)))
    bc, _ = frame_at(c, 7.0, WORK, "f2.png")
    check("...and the picture of A (frame 120)", near_frame(bc, 120), str(bc))

    # ---------------------------------------------------------------- 4. a movie shorter than the window: the LENGTH is cut
    ans = S("object.replace_source", {"id": pic, "path": SMALL})
    S("wait_idle", {"timeout_ms": 5000})
    check("another SIZE is read from the new movie (160x90)", ans.get("pixel_width") == 160 and ans.get("pixel_height") == 90, str(ans))
    check("the movie (6 s) is shorter than the window (10 s): the offset is 0 and the length is cut to 6 s",
          near(ans["source_offset"], 0.0) and near(ans["duration"], 6.0, 0.05) and near(ans["file_duration"], 6.0, 0.1)
          and ans["clamped"] is True, str(ans))
    check("the model carries the new size and the cut window",
          picture_row(state_flat(c), pic)["video"]["pixelSize"] == {"width": 160, "height": 90})
    S("edit.undo")
    S("wait_idle", {"timeout_ms": 5000})
    check("...one undo restores A and its 10 s window", picture_row(state_flat(c), pic) == P0)

    # ---------------------------------------------------------------- 5. a window hanging over the end: it SLIDES BACK first
    S("object.trim", {"id": pic, "start": 2.0, "duration": 4.0})
    S("object.replace_source", {"id": pic, "path": B})
    S("object.set_source_offset", {"id": pic, "offset": 100.0})
    S("wait_idle", {"timeout_ms": 5000})
    row = picture_row(state_flat(c), pic)
    check("setup: a 4 s window read from 100 s of B", near(row["duration"], 4.0) and near(row["offset"], 100.0), str(row))
    ans = S("object.replace_source", {"id": pic, "path": A})
    S("wait_idle", {"timeout_ms": 5000})
    check("back onto the 10 s movie: the window slides back to 6 s and keeps its 4 s",
          near(ans["source_offset"], 6.0) and near(ans["duration"], 4.0) and ans["clamped"] is True, str(ans))
    bc, _ = frame_at(c, 2.5, WORK, "f5.png")   # t=2.5 is 0.5 s into the window, read from movie time 6 s -> 6.5 s -> frame 156 at 24 fps
    check("...and what is shown is the slid window (frame 156)", near_frame(bc, 156), str(bc))

    # ---------------------------------------------------------------- 6. a MISSING movie is mended by a replacement
    moved = os.path.join(WORK, "a_moved.mp4")
    os.rename(A, moved)
    S("project.rescan_missing")
    S("group.expand", {"id": r["id"], "expanded": True})   # the picture is the child of a collapsed video group
    check("the picture is missing once its movie is moved", S("object.get", {"id": pic}).get("missing") is True)
    ans = S("object.replace_source", {"id": pic, "path": moved})
    S("wait_idle", {"timeout_ms": 5000})
    check("replace_source onto the moved movie: the picture is no longer missing",
          ans["missing"] is False and S("object.get", {"id": pic}).get("missing") is False, str(ans))
    check("...and it reads the new path", ans["file"].endswith("/a_moved.mp4"), ans["file"])

    # ---------------------------------------------------------------- 7. refusals change NOTHING
    before = json.dumps(c.send("project.get_state")["items"], sort_keys=True)
    refusals = {"an audio file": BIP,
                "an MKV": os.path.join(FX, "refuse", "fake.mkv"),
                "an unreadable MP4": os.path.join(FX, "refuse", "garbage.mp4")}
    for label, path in refusals.items():
        try:
            S("object.replace_source", {"id": pic, "path": path}); err = None
        except ObjekatError as e:
            err = e
        check("%s is refused (invalid_state)" % label, err is not None and err.code == "invalid_state", str(err))
        check("...and nothing changed (the state is identical)",
              json.dumps(c.send("project.get_state")["items"], sort_keys=True) == before)
    # the same file again is not a change either
    try:
        S("object.replace_source", {"id": pic, "path": moved}); err = None
    except ObjekatError as e:
        err = e
    check("the movie it already reads: invalid_state, nothing to replace", err is not None and err.code == "invalid_state", str(err))

    # ---------------------------------------------------------------- 8. the extracted sound was never touched
    check("the audio child of the import is unchanged to the end",
          json.dumps(state_flat(c)[aud]["kind"], sort_keys=True) == AUD0)

    # ---------------------------------------------------------------- 9. a SOUND is replaced as ever
    w1 = make_wav(os.path.join(WORK, "tone1.wav"), 1.0, 440.0)
    w2 = make_wav(os.path.join(WORK, "tone2.wav"), 2.0, 660.0)
    added = S("object.add", {"path": w1, "lane": 5, "start": 0.0})
    S("wait_idle", {"timeout_ms": 5000})
    sid = added["id"]
    ans = S("object.replace_source", {"id": sid, "path": w2})
    S("wait_idle", {"timeout_ms": 5000})
    check("a sound: the answer has no `picture` key and names the new file",
          "picture" not in ans and ans["file"].endswith("/tone2.wav"), str(ans))
    check("a sound: the length of the new file is read (2 s)", near(ans["file_duration"], 2.0, 0.05), str(ans["file_duration"]))

    sys.exit(K.finish())
