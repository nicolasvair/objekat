#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Lot F — a folded group loads the peaks of its WHOLE composite (nested, mixed, 3 levels, infinite bus).

The bug: on opening a session, a group that holds only groups drew NO waveform until it had been
opened and closed again, because only the DIRECT clip children of a folded group were ever asked
of the waveform cache while the composite draws every descendant (@see
`GroupWaveformDrawing.expand`, `SoundObject.compositeAudioPaths`). An infinite bus loaded nothing.
A muted descendant is NOT loaded (the composite leaves it out), and un-muting it must make its
waveform appear WITHOUT opening / closing anything.

WHY TWO PROCESSES. The waveform cache is shared by the whole process, and a clip laid at the root
before being grouped is loaded while the project is built. So the project is BUILT in a fresh
headless instance (phase A), saved, that instance is killed, and the project is OPENED in a fresh
instance WITH a window (phase B) whose cache is empty. Headless proves nothing about the cache
(no Canvas, `ensureWaveformsLoaded` never fires), hence phase B.

WHY IT NEVER TAKES THE FOREGROUND. Phase B is launched with `open -g -n` (do not activate), the
frontmost application is read before and after, and the scenario FAILS at once if OBJEKAT came to
the front. It never sends `view.*` nor `input.*` (they activate the app, `InputSynth.swift`),
and never calls `group.expand` in phase B (the folded state is stored in the file).

    ./scenario_nested_group_waveform.py /path/to/objekat.app

Fixtures: 9 distinct 1 s WAVs (`ctrl a b c d e x f g`).

    ctrl                              witness at the root (proves the Canvas draws)
    F1 = ( G1=(a,b)  G2=(c, d MUTED)  G6=(g) MUTED )      group of groups + muted descendants
    F3 = ( x, G3=( G4=(e) ) )                              mixed + 3 levels
    B  = ( G5=(f) )  made INFINITE                         infinite bus holding a group
    every group folded.

Measure = `mipmaps_computed + mipmaps_read_from_disk` of `perf.waveforms` (each `load` of a
distinct file counts for one). Expected after opening: 7 (ctrl a b c x e f); un-mute d: 8;
un-mute G6 (g): 9; re-mute / un-mute d: still 9 (the cache is idempotent). On a build WITHOUT the
fix the first count is 2 (ctrl and x only): that is the red this scenario must show.

If a count is off by an unexplained amount the scenario reports the raw `perf.waveforms` and
stops: it does not adjust the expectation.

Exit: 0 if every assertion passes, 1 otherwise, 2 for a usage error.
"""

import array
import math
import os
import shutil
import signal
import socket as _socket
import subprocess
import sys
import tempfile
import time
import wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2 or not sys.argv[1].endswith(".app"):
    print(__doc__)
    sys.exit(2)

APP = os.path.abspath(sys.argv[1])
EXE = os.path.join(APP, "Contents", "MacOS", "objekat")
if not os.path.isfile(EXE):
    print("no executable at %s" % EXE)
    sys.exit(2)

fails = []
cleanup_dirs = []
cleanup_pids = []


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


class Abort(Exception):
    pass


# ── helpers ───────────────────────────────────────────────────────────────────

def make_wav(path, freq, seconds=1.0, rate=22050):
    n = int(round(seconds * rate))
    samples = array.array("h", (int(12000 * math.sin(2 * math.pi * freq * i / rate)) for i in range(n)))
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(samples.tobytes())
    return path


def pid_for_socket(sock_path):
    try:
        out = subprocess.check_output(["lsof", "-t", sock_path], text=True, stderr=subprocess.DEVNULL)
        pids = [int(p) for p in out.split()]
        return pids[0] if pids else None
    except Exception:
        return None


def frontmost_pid():
    """The pid of the frontmost application (NSWorkspace, falling back on lsappinfo)."""
    try:
        from AppKit import NSWorkspace
        app = NSWorkspace.sharedWorkspace().frontmostApplication()
        return int(app.processIdentifier()) if app is not None else None
    except ImportError:
        pass
    try:
        asn = subprocess.check_output(["lsappinfo", "front"], text=True).strip()
        info = subprocess.check_output(["lsappinfo", "info", "-only", "pid", asn], text=True)
        return int(info.split("=")[-1].strip())
    except Exception:
        return None


def window_count(pid):
    import Quartz
    info = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionAll, Quartz.kCGNullWindowID)
    return sum(1 for w in info if w.get("kCGWindowOwnerPID") == pid)


def wait_socket(sock_path, timeout_s=90.0):
    deadline = time.time() + timeout_s
    while time.time() < deadline:
        if os.path.exists(sock_path):
            s = _socket.socket(_socket.AF_UNIX, _socket.SOCK_STREAM)
            try:
                s.connect(sock_path)
                s.close()
                return
            except OSError:
                s.close()
        time.sleep(0.2)
    raise Abort("the socket %s never came up" % sock_path)


def kill_pid(pid):
    if pid is None:
        return
    try:
        os.kill(pid, signal.SIGTERM)
    except ProcessLookupError:
        return
    for _ in range(50):
        try:
            os.kill(pid, 0)
        except ProcessLookupError:
            return
        time.sleep(0.1)
    try:
        os.kill(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass


def total(stats):
    return stats["mipmaps_computed"] + stats["mipmaps_read_from_disk"]


def settle_total(cmd, quiet_s=1.5, timeout_s=60.0):
    """Polls `perf.waveforms` until nothing is in flight AND the count has not moved for
    `quiet_s` (the load is requested by the next drawing pass of the blocks layer, so a first
    `in_flight == 0` can precede the request). Returns the last `perf.waveforms`."""
    deadline = time.time() + timeout_s
    last = None
    last_change = time.time()
    stats = None
    while time.time() < deadline:
        stats = cmd("perf.waveforms")
        t = total(stats)
        if t != last:
            last = t
            last_change = time.time()
        if stats["in_flight"] == 0 and time.time() - last_change >= quiet_s:
            return stats
        time.sleep(0.1)
    raise Abort("waveform cache never settled: %r" % (stats,))


# ── the scenario ──────────────────────────────────────────────────────────────

root = os.path.realpath(tempfile.mkdtemp(prefix="objekat-nested-wf-", dir="/tmp"))
cleanup_dirs.append(root)
sock_dir = os.path.realpath(tempfile.mkdtemp(prefix="onw-", dir="/tmp"))   # short: UNIX socket paths are ~104 chars
cleanup_dirs.append(sock_dir)
project_dir = os.path.join(root, "proj")
os.makedirs(project_dir)
project_path = os.path.join(project_dir, "nested.objekat")

NAMES = ["ctrl", "a", "b", "c", "d", "e", "x", "f", "g"]
wavs = {n: make_wav(os.path.join(root, n + ".wav"), 200.0 + 60.0 * i) for i, n in enumerate(NAMES)}

ids = {}   # name -> object id (clips and groups)

try:
    # ── Phase A — build the project in a HEADLESS instance ────────────────────
    sock_a = os.path.join(sock_dir, "a.sock")
    proc_a = subprocess.Popen([EXE, "--headless", "--api", "--no-recent", "--no-audio",
                               "--socket=" + sock_a],
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    cleanup_pids.append(proc_a.pid)
    wait_socket(sock_a)
    with ObjekatClient(sock_a) as c:
        def cmd(name, **params):
            return c.send(name, params or None)

        check("phase A: --no-recent honoured", cmd("app.info").get("records_recent_projects") is False)
        wc = window_count(proc_a.pid)
        check("phase A: the headless instance owns no window", wc == 0, "windows=%d" % wc)

        cmd("project.new")
        # One clip per file on its own lane, all at t = 0 (everything fits in the first rows).
        for lane, n in enumerate(NAMES):
            ids[n] = cmd("object.add", path=wavs[n], lane=lane, start=0.0)["id"]

        def group(name, members):
            ids[name] = cmd("group.create", ids=[ids[m] for m in members])["id"]

        group("G1", ["a", "b"])
        group("G2", ["c", "d"])
        group("G6", ["g"])
        group("F1", ["G1", "G2", "G6"])
        group("G4", ["e"])
        group("G3", ["G4"])
        group("F3", ["x", "G3"])
        group("G5", ["f"])
        group("B", ["G5"])

        cmd("object.set_mute", ids=[ids["d"]], muted=True)
        cmd("object.set_mute", ids=[ids["G6"]], muted=True)
        cmd("object.set_infinite", id=ids["B"], on=True)
        # `isExpanded` is stored in the file: fold EVERY group so the project opens folded.
        for g in ["G1", "G2", "G6", "F1", "G4", "G3", "F3", "G5", "B"]:
            check("phase A: %s is folded" % g,
                  cmd("group.expand", id=ids[g], expanded=False).get("expanded") is False)

        cmd("project.save_as", path=project_path)
        cmd("wait_idle", timeout_ms=10000)

    kill_pid(proc_a.pid)
    try:
        proc_a.wait(timeout=10)
    except subprocess.TimeoutExpired:
        pass
    wf = os.path.join(project_dir, "waveforms")
    if os.path.isdir(wf):
        shutil.rmtree(wf)      # everything in phase B is a COMPUTE, not a disk read
    check("phase A: the project file exists", os.path.exists(project_path), project_path)

    # ── Phase B — the same project, a fresh instance WITH a window, in the background ──
    front_before = frontmost_pid()
    print("  frontmost application before launch: pid %r" % front_before)
    sock_b = os.path.join(sock_dir, "b.sock")
    subprocess.check_call(["open", "-g", "-n", "-a", APP, "--args", "--api", "--no-recent",
                           "--no-audio", "--socket=" + sock_b])
    wait_socket(sock_b)
    pid_b = pid_for_socket(sock_b)
    if pid_b is None:
        raise Abort("could not resolve the pid behind %s" % sock_b)
    cleanup_pids.append(pid_b)

    front_after_launch = frontmost_pid()
    if front_after_launch == pid_b:
        check("phase B: OBJEKAT did NOT come to the foreground on launch", False,
              "frontmost pid == %d" % pid_b)
        raise Abort("the instance took the foreground — stopping at once")
    check("phase B: OBJEKAT did NOT come to the foreground on launch", True)

    with ObjekatClient(sock_b) as c:
        def cmd(name, **params):
            return c.send(name, params or None)

        check("phase B: --no-recent honoured", cmd("app.info").get("records_recent_projects") is False)
        # NO `group.expand`, NO `view.*`, NO `input.*` anywhere below: that is the whole point
        # (the folded state comes from the file; the foreground is never taken).
        cmd("project.new")
        probe = cmd("waveform.preload")        # empty project: no path, loads nothing
        if probe.get("available") is not True:
            check("phase B: waveform.preload is available (this instance draws a Canvas)", False,
                  "available=%r — the window is not drawn: cannot conclude" % probe.get("available"))
            raise Abort("no Canvas in phase B")
        check("phase B: waveform.preload is available (this instance draws a Canvas)", True)
        check("phase B: the empty project loaded nothing", probe.get("paths") in (0, None), str(probe))

        cmd("perf.waveforms", reset=True)
        cmd("project.open", path=project_path)
        cmd("wait_idle", timeout_ms=30000)
        stats = settle_total(cmd)
        if total(stats) == 0:
            # The witness `ctrl` alone should already have been drawn. Give the canvas a nudge
            # through the SELECTION (no view.*, no input.*), once.
            print("  total is 0 after settling: nudging the canvas through the selection")
            cmd("selection.set", ids=[ids["ctrl"]])
            cmd("selection.clear")
            stats = settle_total(cmd)
            if total(stats) == 0:
                check("phase B: the witness (ctrl) was drawn — the window is drawn at all", False,
                      "perf.waveforms=%r" % (stats,))
                raise Abort("the window is not drawn: neither 'bug fixed' nor 'bug present' can be concluded")

        t1 = total(stats)
        print("  after opening, perf.waveforms = %r" % (stats,))
        check("1. after opening, every group folded: 7 files loaded (ctrl a b c x e f; d and g muted, NOT loaded)",
              t1 == 7, "total=%d (on an unfixed build: 2 = ctrl and x)" % t1)
        if t1 != 7:
            raise Abort("unexpected count after opening — raw stats above; not adjusting the expectation")

        front = frontmost_pid()
        check("phase B: still not in the foreground after the load", front != pid_b, "frontmost pid=%r" % front)

        # 2. un-mute d (a clip inside G2): its file must be requested, no group opened.
        cmd("object.set_mute", ids=[ids["d"]], muted=False)
        stats = settle_total(cmd)
        print("  after un-muting d, perf.waveforms = %r" % (stats,))
        check("2. un-muting d loads its file, with NO group.expand: total = 8", total(stats) == 8,
              "total=%d" % total(stats))
        if total(stats) != 8:
            raise Abort("unexpected count after un-muting d — raw stats above")

        # 3. un-mute G6 (a muted SUBGROUP holding g).
        cmd("object.set_mute", ids=[ids["G6"]], muted=False)
        stats = settle_total(cmd)
        print("  after un-muting G6, perf.waveforms = %r" % (stats,))
        check("3. un-muting the subgroup G6 loads g, with NO group.expand: total = 9", total(stats) == 9,
              "total=%d" % total(stats))
        if total(stats) != 9:
            raise Abort("unexpected count after un-muting G6 — raw stats above")

        # 4. (by construction) group.expand was never called in phase B — see the comments above.

        # 5. re-mute then un-mute d: already in the cache, `load` is idempotent.
        cmd("object.set_mute", ids=[ids["d"]], muted=True)
        settle_total(cmd)
        cmd("object.set_mute", ids=[ids["d"]], muted=False)
        stats = settle_total(cmd)
        print("  after re-muting then un-muting d, perf.waveforms = %r" % (stats,))
        check("5. re-muting then un-muting d changes nothing: total still 9", total(stats) == 9,
              "total=%d" % total(stats))

        # 6. never in the foreground at any point.
        front = frontmost_pid()
        check("6. OBJEKAT was never in the foreground (final reading)", front != pid_b, "frontmost pid=%r" % front)
        check("6. ... and the frontmost application is the one it was before the launch",
              front == front_before, "before=%r now=%r" % (front_before, front))

        cmd("project.new")

except Abort as e:
    print("\nABORTED: %s" % e)
    fails.append("aborted: %s" % e)
except ObjekatError as e:
    print("\nAPI ERROR: %s" % e)
    fails.append("api error: %s" % e)
finally:
    for pid in cleanup_pids:
        kill_pid(pid)
    for d in cleanup_dirs:
        shutil.rmtree(d, ignore_errors=True)

print("\nALL PASS" if not fails else "\n%d FAILURE(S): %s" % (len(fails), ", ".join(fails)))
sys.exit(0 if not fails else 1)
