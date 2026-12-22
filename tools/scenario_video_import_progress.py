#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""How far a video import has got (`video.import_status`, what the timeline's circle reads).

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en --socket=/tmp/vp.sock
    ./scenario_video_import_progress.py /tmp/vp.sock /path/to/scratch   # fixtures (`fx/`) and projects

What it asserts:
  * a long PCM movie (a WAV is written): the fraction only goes up, through several values strictly between
    0 and 1, the block is shown at the lane and instant asked for, and the job is gone at the end;
  * a long AAC movie (the stream is kept, no WAV): the same;
  * an AAC whose verification fails, so that a WAV is written after all: the circle starts over ONCE;
  * two imports at once: two jobs, each with its own fraction, both gone at the end;
  * a cancel and a FAILED import (its staging folder pulled away) leave no job, no object, no file;
  * a movie without sound never shows a block.

Exit: 0 if every assertion passes, 1 otherwise.
"""
import os, sys, threading, time, subprocess
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from video_scenario_common import *  # noqa

if len(sys.argv) < 3:
    print(__doc__); sys.exit(2)
SOCK, SCRATCH = sys.argv[1], sys.argv[2]
FX = make_fixtures(os.path.join(SCRATCH, "fx"))
K = Checker(); check = K.check
PROJ = os.path.join(SCRATCH, "progress_proj")

def long_movie(name, fmt, seconds=480):
    """The picture of a corpus movie over a long sound track, built with AVFoundation. The AAC one is cut at
    the tail by an edit list: the kept stream is longer than what the source plays, hence the fallback."""
    dest = os.path.join(FX, name)
    if os.path.exists(dest): return dest
    src = r'''
import Foundation
import AVFoundation
let a = CommandLine.arguments
let sr = 48000.0, seconds = Double(a[4])!
let tmp = URL(fileURLWithPath: a[2] + "." + (a[3] == "aac" ? "m4a" : "wav"))
do {
    let s: [String: Any] = a[3] == "aac"
      ? [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sr, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128000]
      : [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sr, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 16]
    let f = try AVAudioFile(forWriting: tmp, settings: s)
    let n = AVAudioFrameCount(sr * 10)
    let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: n)!; b.frameLength = n
    for c in 0..<2 { for i in 0..<Int(n) { b.floatChannelData![c][i] = 0.2 * sinf(Float(i) * 0.05) } }
    for _ in 0..<Int(seconds / 10) { try f.write(from: b) }
}
let v = AVURLAsset(url: URL(fileURLWithPath: a[1])), s = AVURLAsset(url: tmp)
let m = AVMutableComposition()
let vt = try await v.loadTracks(withMediaType: .video)[0], at = try await s.loadTracks(withMediaType: .audio)[0]
try m.addMutableTrack(withMediaType: .video, preferredTrackID: 0)!.insertTimeRange(try await vt.load(.timeRange), of: vt, at: .zero)
try m.addMutableTrack(withMediaType: .audio, preferredTrackID: 0)!.insertTimeRange(try await at.load(.timeRange), of: at, at: .zero)
let e = AVAssetExportSession(asset: m, presetName: AVAssetExportPresetPassthrough)!
try await e.export(to: URL(fileURLWithPath: a[2]), as: .mov)
try? FileManager.default.removeItem(at: tmp)
'''
    code = os.path.join(SCRATCH, "longmovie", "main.swift")
    os.makedirs(os.path.dirname(code), exist_ok=True)
    with open(code, "w") as fh: fh.write(src)
    exe = os.path.join(SCRATCH, "longmovie", "gen")
    subprocess.run(["swiftc", "-O", code, "-o", exe], check=True)
    subprocess.run([exe, os.path.join(FX, "pcm16.mov"), dest, fmt, str(seconds)], check=True)
    return dest

def long_aac(name, seconds=480):
    """A plain AAC movie, by the corpus' own generator (at 5 fps, it is the sound that counts)."""
    dest = os.path.join(FX, name)
    if os.path.exists(dest): return dest
    d = os.path.join(SCRATCH, "longaac"); os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "gen.swift"), "w") as fh:
        fh.write("""import Foundation
import AVFoundation
@main struct Gen { static func main() async throws {
    var s = VideoFixtureSpec(url: URL(fileURLWithPath: CommandLine.arguments[1]))
    s.container = .mp4; s.fps = 5; s.seconds = %d; s.codec = .h264
    var a = VideoFixtureSpec.Audio(); a.kind = .aac; a.impulseSeconds = 2; s.audio = [a]
    try await VideoFixtures.make(s)
} }
""" % seconds)
    subprocess.run(["swiftc", "-O", "-parse-as-library", os.path.join(HERE, "make_video_fixtures.swift"),
                    os.path.join(d, "gen.swift"), "-o", os.path.join(d, "gen")], check=True, capture_output=True)
    subprocess.run([os.path.join(d, "gen"), dest], check=True)
    return dest

PCM = long_movie("prog_pcm.mov", "pcm"); FALLBACK = long_movie("prog_fallback.mov", "aac"); AAC = long_aac("prog_aac.mp4")

def files():
    d = os.path.join(PROJ, "samples", "video")
    return sorted(os.listdir(d)) if os.path.isdir(d) else []

with ObjekatClient(SOCK) as c:
    S = c.send
    new_saved_project(c, PROJ, "prog")

    def follow(jobs, action=None):
        """Runs the imports `jobs` ([params]) at once, each on its connection; polls the status until they end.
        Returns (statuses seen, outcomes). `action(status)` is called once, at the first one past 0."""
        outs = [{} for _ in jobs]
        def go(p, out):
            with ObjekatClient(SOCK) as c2:
                try: out["r"] = c2.send("video.import", p)
                except ObjekatError as e: out["e"] = e
        ths = [threading.Thread(target=go, args=(p, o)) for p, o in zip(jobs, outs)]
        for t in ths: t.start()
        seen = []
        while any(t.is_alive() for t in ths):
            st = S("video.import_status"); seen.append(st)
            if action and any(j["fraction"] > 0 for j in st["jobs"]):
                action(st); action = None
            time.sleep(0.01)
        for t in ths: t.join()
        return seen, outs

    def fractions(seen, name): return [j["fraction"] for s in seen for j in s["jobs"] if j["file"] == name and j["shown"]]
    def idle(label):
        st = S("video.import_status")
        check(label + ": no job left (the block is gone)", st["running"] is False and st["jobs"] == [] and st["fraction"] == 0, str(st))

    def restarts(f): return sum(1 for a, b in zip(f, f[1:]) if b < a)

    for path, label, lane, written, back in ((PCM, "PCM", 2, "wav16", 0), (AAC, "AAC", 4, "kept", 0),
                                             (FALLBACK, "AAC fallback", 6, "wav16", 1)):
        name = os.path.basename(path)
        seen, outs = follow([{"path": path, "lane": lane, "start": 3.0}])
        f = fractions(seen, name); mid = sorted({x for x in f if 0 < x < 1})
        print("      %s: %d readings, %d distinct between 0 and 1: %s" % (label, len(f), len(mid), mid[:12]))
        check(label + ": imported, written = " + written, "r" in outs[0] and outs[0]["r"]["audio_tracks"][0]["written"] == written, str(outs[0]))
        check(label + ": the fraction advances (5 steps or more between 0 and 1)", len(mid) >= 5, str(mid))
        check(label + ": it starts over %d time(s)" % back, restarts(f) == back, str(restarts(f)))
        j = [j for s in seen for j in s["jobs"] if j["shown"]]
        check(label + ": the block is where the video will land", bool(j) and all(x["lane"] == lane and x["start"] == 3.0 for x in j))
        idle(label)
        S("edit.undo"); S("wait_idle", {"timeout_ms": 10000})
        for n in files(): os.remove(os.path.join(PROJ, "samples", "video", n))

    seen, outs = follow([{"path": PCM, "lane": 0, "start": 0.0}, {"path": AAC, "lane": 6, "start": 1.0}])
    both = [s for s in seen if len([j for j in s["jobs"] if j["shown"]]) == 2]
    check("two at once: two blocks shown together", len(both) > 0, str(len(seen)))
    check("two at once: each has its own fraction", any(s["jobs"][0]["fraction"] != s["jobs"][1]["fraction"] for s in both))
    for p in (PCM, AAC):
        f = fractions(seen, os.path.basename(p)); check("two at once: %s never goes back" % os.path.basename(p), f == sorted(f))
    check("two at once: both imported", all("r" in o for o in outs), str(outs)[:300]); idle("two at once")
    S("edit.undo"); S("edit.undo"); S("wait_idle", {"timeout_ms": 10000})
    for n in files(): os.remove(os.path.join(PROJ, "samples", "video", n))

    n0 = S("app.info")["object_count"]
    seen, outs = follow([{"path": PCM, "lane": 0}, {"path": AAC, "lane": 6}], action=lambda st: S("video.import_cancel"))
    check("cancel: every running import answers 'cancelled'", all("e" in o and o["e"].details["reason"] == "cancelled" for o in outs), str(outs)[:300])
    idle("cancel")
    check("cancel: no object, no file", S("app.info")["object_count"] == n0 and files() == [], str(files()))

    # A failure: the staging folder is taken away as soon as the copy shows progress, and the final
    # move finds nothing.
    import glob, shutil
    def pull(st):
        for d in glob.glob(os.path.join(PROJ, "samples", "video", ".staging-*")): shutil.rmtree(d)
    seen, outs = follow([{"path": PCM, "lane": 0}], action=pull)
    check("failure: the import answers 'extraction_failed'", "e" in outs[0] and outs[0]["e"].details["reason"] == "extraction_failed", str(outs)[:300])
    check("failure: it had shown its progress before", any(x > 0 for x in fractions(seen, "prog_pcm.mov")))
    idle("failure")
    check("failure: no object, no file", S("app.info")["object_count"] == n0 and files() == [], str(files()))

    seen, outs = follow([{"path": os.path.join(FX, "silent.mp4"), "lane": 0}])
    check("no sound: imported, and no block was ever shown", "r" in outs[0] and not any(j["shown"] for s in seen for j in s["jobs"]))
    idle("no sound")

sys.exit(K.finish())
