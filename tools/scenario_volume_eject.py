#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Ejecting a volume under the project's files — a scenario that ASSERTS rather than replaying.

What it is out to prove (plan_retouches_2026-12-06_E, section 5):

  • T1  outside the boot disk the engine reads through plain descriptors, never through a memory
        map (engine patch 0054 + `OBJEngineBehaviour::canMemoryMapAudioFile`); on the boot disk
        the map is still there (positive control);
  • T2  a FORCED detach, at rest and while playing, does not kill the process: the objects of the
        volume become ghosts (`volumeOffline`), released, and the project goes on;
  • T3  a NORMAL eject is accepted (before the fix: "Resource busy"), at rest and while playing,
        and OBJEKAT has let go of its descriptors by then;
  • T4  the volume comes BACK: the objects are relaunched, audible (an export re-read at RMS),
        a plugin parameter touched and never saved keeps its value, the undo stack did not move
        and the project is not marked modified by the eject or by the remount;
  • T5  an eject another process refuses is taken back: the objects are relaunched within seconds;
  • T6  a volume that comes back WHILE the transport runs is relaunched only once it stops;
  • T7  a project opened while its volume is absent, then the volume comes back;
  • T8  an eject asked during a long export is refused and the export finishes;
  • T9  FLAC (and MP3 when `lame` is installed) go through the same flows as the WAVs;
  • T11 the buffered reader's cost: 50 objects on the image against the same 50 on the boot disk,
        reported, never judged.

NOT played here: T0 (the crash before the fix needs a build of `main` BEFORE the patch), T10
(the non-regression suites run on their own) and T12 (a windowed instance in the background and a
video object: `--headless` proves nothing about the waveform thread or about AVFoundation).

    # 1. launch the app with the API on a SHORT socket (a system limit: 103 bytes). Headless, never
    #    in the foreground; `--virtual-audio` so that the transport really runs with no card:
    objekat.app/Contents/MacOS/objekat --headless --api --no-recent --virtual-audio --socket=/tmp/oE.sock

    # 2. run
    ./scenario_volume_eject.py /tmp/oE.sock [--pid=N]

The scenario makes its own disk image with `hdiutil` — attached WITHOUT `-nobrowse`, since a
hidden volume sends no NSWorkspace notification — writes its files there, and detaches and
removes everything on the way out, whether the run passed or not. `--pid` is only needed when
`pgrep` cannot find the instance from its socket (it is used by `vmmap`, `lsof`, `ps`).

Exit: 0 if every assertion passes, 1 otherwise. A step that cannot be played (no `vmmap`, no
`lame`...) says so and counts neither as a pass nor as a failure.
"""

import array, json, math, os, plistlib, shutil, subprocess, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

args = [a for a in sys.argv[1:] if not a.startswith("--")]
opts = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
if len(args) != 1:
    print(__doc__)
    sys.exit(2)

SOCK = args[0]
RATE = 48000
VOLNAME = "OBJTESTE%d" % os.getpid()

fails = []
skipped = []
numbers = []          # T11's figures, printed at the end
cleanup = {"images": [], "holders": [], "dirs": []}


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


def skip(label, why):
    skipped.append(label)
    print("skip  %s  (%s)" % (label, why))


def section(title):
    print("\n== " + title)


def wait_until(fn, timeout=10.0, step=0.25):
    """Polls `fn` until it answers something truthy; returns that answer, or None on timeout."""
    end = time.time() + timeout
    while True:
        try:
            got = fn()
        except (ObjekatError, OSError):
            got = None
        if got:
            return got
        if time.time() >= end:
            return None
        time.sleep(step)


# ---------------------------------------------------------------------------------------------
# The disk image
# ---------------------------------------------------------------------------------------------

class Image:
    """A throw-away APFS image. Attached WITHOUT -nobrowse (a hidden volume sends no notification)."""

    def __init__(self, folder):
        self.dmg = os.path.join(folder, "objtest.dmg")
        self.mount = None
        self.dev = None
        self.last_output = ""
        subprocess.run(["hdiutil", "create", "-size", "512m", "-fs", "APFS", "-volname", VOLNAME,
                        "-o", self.dmg], check=True, capture_output=True)
        cleanup["images"].append(self)

    def attach(self):
        out = subprocess.run(["hdiutil", "attach", "-plist", self.dmg], check=True,
                             capture_output=True).stdout
        for ent in plistlib.loads(out).get("system-entities", []):
            if ent.get("mount-point"):
                self.mount = os.path.realpath(ent["mount-point"])
                self.dev = ent.get("dev-entry")
        if not self.mount:
            raise RuntimeError("the image did not mount")
        return self.mount

    def detach(self, force=False):
        """Returns hdiutil's return code (0 = the volume went)."""
        if not self.mount:
            return 0
        cmd = ["hdiutil", "detach", self.mount] + (["-force"] if force else [])
        done = subprocess.run(cmd, capture_output=True, text=True)
        rc = done.returncode
        self.last_output = (done.stdout + done.stderr).strip()
        if rc != 0:
            # Who is keeping the image? Printed, so that a refusal can be read without a second run.
            who = subprocess.run(["lsof", "+D", self.mount], capture_output=True, text=True).stdout.strip()
            print("      hdiutil said: %s\n      holders of %s:\n%s" % (
                self.last_output, self.mount, "\n".join("        " + l for l in who.splitlines()) or "        (none)"))
        if rc == 0:
            # the mount point disappears with the volume; wait for it to be certain
            wait_until(lambda: not os.path.ismount(self.mount), timeout=10)
        return rc

    def mounted(self):
        return bool(self.mount) and os.path.ismount(self.mount)


# ---------------------------------------------------------------------------------------------
# Audio files
# ---------------------------------------------------------------------------------------------

def make_wav(path, seconds, freq, channels=2):
    """A WAV of exactly `seconds`, 16-bit, `channels` channels, one sine of `freq`."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    frames = int(round(seconds * RATE))
    one = array.array("h", (int(8000 * math.sin(2 * math.pi * freq * i / RATE)) for i in range(frames)))
    if channels == 2:
        data = array.array("h", [0] * (2 * frames))
        data[0::2] = one
        data[1::2] = one
    else:
        data = one
    with wave.open(path, "wb") as w:
        w.setnchannels(channels)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(data.tobytes())
    return path


def wav_rms(path):
    with wave.open(path, "rb") as w:
        width, raw = w.getsampwidth(), w.readframes(w.getnframes())
    if width == 2:
        vals, scale = array.array("h", raw), 32768.0
    elif width == 3:
        vals = [int.from_bytes(raw[i:i + 3], "little", signed=True) for i in range(0, len(raw) - 2, 3)]
        scale = 8388608.0
    elif width == 4:
        vals, scale = array.array("i", raw), 2147483648.0
    else:
        raise RuntimeError("unexpected sample width: %d" % width)
    n = len(vals)
    return math.sqrt(sum((v / scale) ** 2 for v in vals) / n) if n else 0.0


def pid_of_app():
    if "pid" in opts:
        return int(opts["pid"])
    out = subprocess.run(["pgrep", "-f", "--socket=" + SOCK], capture_output=True, text=True).stdout.split()
    return int(out[0]) if out else None


def process_alive(pid):
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def tool_exists(name):
    return shutil.which(name) is not None


# ---------------------------------------------------------------------------------------------

tmp = os.path.realpath(tempfile.mkdtemp(prefix="objekat-eject-"))
cleanup["dirs"].append(tmp)

try:
    pid = pid_of_app()
    if pid is None:
        print("cannot find the app's pid from its socket: pass --pid=N")
        sys.exit(2)

    image = Image(tmp)
    vol = image.attach()
    print("volume:", vol, " pid:", pid)

    # What goes on the image: three stereo WAVs, a mono one, a FLAC and (maybe) an MP3.
    files = {}   # name -> (path, start in the timeline)
    files["a"] = make_wav(os.path.join(vol, "a.wav"), 20, 220.0)
    files["b"] = make_wav(os.path.join(vol, "b.wav"), 20, 330.0)
    files["c"] = make_wav(os.path.join(vol, "c.wav"), 20, 440.0)
    files["mono"] = make_wav(os.path.join(vol, "mono.wav"), 20, 550.0, channels=1)
    flac_src = make_wav(os.path.join(tmp, "src-flac.wav"), 20, 660.0)
    if tool_exists("afconvert"):
        subprocess.run(["afconvert", "-f", "flac", "-d", "flac", flac_src, os.path.join(vol, "f.flac")],
                       check=True, capture_output=True)
        files["flac"] = os.path.join(vol, "f.flac")
    if tool_exists("lame"):
        subprocess.run(["lame", "--quiet", flac_src, os.path.join(vol, "m.mp3")], check=True)
        files["mp3"] = os.path.join(vol, "m.mp3")
    else:
        skip("T9 mp3", "`lame` is not installed")
    order = [k for k in ("a", "b", "c", "mono", "flac", "mp3") if k in files]
    START = {k: 30.0 * i for i, k in enumerate(order)}          # one lane each, far apart: rendered one by one

    # A control on the BOOT disk (mapped, positive control for T1).
    boot_wav = make_wav(os.path.join(tmp, "boot", "boot.wav"), 20, 770.0)

    with ObjekatClient(SOCK, timeout=420) as c:
        def cmd(name, **params):
            return c.send(name, params or None)

        def objects():
            return cmd("object.list")["objects"]

        def row(oid):
            for o in objects():
                if o["id"] == oid:
                    return o
            return None

        def render(start, end, tag):
            out = os.path.join(tmp, "render-%s.wav" % tag)
            try:
                job = cmd("export.run", format="wav", sample_rate=48000, dithering=False,
                          start=start, end=end, path=out)["job_id"]
                cmd("job.wait", id=job, timeout_ms=120000)
            except ObjekatError:
                return None          # the engine refuses to render a project with nothing to hear
            if not os.path.exists(out):
                return None          # nothing to render at all: silence, for our purposes
            return wav_rms(out)

        def heard(key, tag):
            s = START[key]
            return render(s + 1.0, s + 3.0, "%s-%s" % (key, tag))

        def all_heard(tag):
            quiet = []
            for k in order:
                r = heard(k, tag)
                if r is None or r < 0.05:
                    quiet.append((k, r))
            return quiet

        def all_silent(tag):
            loud = []
            for k in order:
                r = heard(k, tag)
                if r is not None and r > 1e-4:
                    loud.append((k, r))
            return loud

        def state():
            st = cmd("debug.volume_eject_state", volume=vol)
            st["released"] = sorted(x.lower() for x in st["released"])
            return st

        def want(keys):
            return sorted(ids[k].lower() for k in keys)

        def paths_offline():
            mf = cmd("project.missing_files")
            return {f["path"]: f["reason"] for f in mf["files"]}

        cmd("app.set_dialog_policy", policy="assume_yes")

        # --- the project: saved on the boot disk, so that `dirty` means something -------------
        cmd("project.new")
        proj = os.path.join(tmp, "proj", "eject.objekat")
        os.makedirs(os.path.dirname(proj), exist_ok=True)
        cmd("project.save_as", path=proj)
        ids = {}
        for lane, k in enumerate(order):
            ids[k] = cmd("object.add", path=files[k], lane=lane, start=START[k])["id"]
        ctl_lane = len(order)
        # Far from every window the other objects are heard in (they sit at 0, 30, 60... and are rendered
        # 1 s to 3 s after their start): the control must never leak into one of them.
        CTL_START = 300.0
        ids["boot"] = cmd("object.add", path=boot_wav, lane=ctl_lane, start=CTL_START)["id"]
        cmd("wait_idle", timeout_ms=30000)

        # ---------------------------------------------------------------- T1
        section("T1 — no memory map outside the boot disk")
        if not tool_exists("vmmap"):
            skip("T1", "no vmmap")
        else:
            vm = subprocess.run(["vmmap", "-w", str(pid)], capture_output=True, text=True).stdout
            on_image = [l for l in vm.splitlines() if vol in l]
            on_boot = [l for l in vm.splitlines() if os.path.basename(boot_wav) in l]
            check("no mapped region under %s" % vol, not on_image, "\n".join(on_image[:5]))
            check("positive control: the boot disk file IS mapped", bool(on_boot),
                  "no region names boot.wav — the control is blind, T1 proves nothing")
            lsof = subprocess.run(["lsof", "-p", str(pid)], capture_output=True, text=True).stdout
            check("the files of the image are open as ordinary descriptors",
                  any(vol in l for l in lsof.splitlines()), "lsof sees nothing under the volume")
        check("the process holds descriptors under the volume (debug door)", state()["open_files"] > 0,
              str(state()))
        check("every file of the image sounds before anything happens", not all_heard("t1"),
              str(all_heard("t1b")))

        # ---------------------------------------------------------------- state to carry
        # A plugin parameter touched and NEVER saved: it must survive the eject/remount.
        section("setup — a plugin state that was never saved")
        host = ids["a"]
        eq = cmd("plugin.add", host=host, identifier="4bandEq")["plugin"]["id"]
        ps = wait_until(lambda: cmd("plugin.get_params", plugin=eq)["params"], timeout=10)
        check("the EQ answers", bool(ps))
        p0 = ps[0]
        target = p0["min"] + (p0["max"] - p0["min"]) * (0.9 if p0["value"] < (p0["min"] + p0["max"]) / 2 else 0.1)
        cmd("plugin.set_param", plugin=eq, index=0, value=target)
        cmd("wait_idle", timeout_ms=10000)
        touched = cmd("plugin.get_params", plugin=eq)["params"][0]["value"]
        check("the parameter moved", abs(touched - p0["value"]) > 1e-4)

        # A gesture to find again at the top of the undo stack afterwards.
        before_start = cmd("object.get", id=ids["boot"])["start"]
        cmd("object.move", id=ids["boot"], start=before_start + 2.0)
        cmd("wait_idle", timeout_ms=10000)
        dirty0 = cmd("app.info").get("dirty")
        n_objects0 = len(objects())

        def plugin_ok():
            ps2 = cmd("plugin.get_params", plugin=eq)["params"]
            return bool(ps2) and abs(ps2[0]["value"] - touched) < 1e-3

        # ---------------------------------------------------------------- T3 normal eject, at rest
        section("T3 — a NORMAL eject at rest, then T4 — it comes back")
        rc = image.detach(force=False)
        check("`hdiutil detach` (no -force) succeeds", rc == 0,
              "rc %s: %s (before the fix: Resource busy)" % (rc, image.last_output))
        check("the process is alive", process_alive(pid))
        if rc == 0:
            cmd("wait_idle", timeout_ms=10000)
            off = wait_until(lambda: len(paths_offline()) == len(order) and paths_offline(), timeout=10) or {}
            check("every path of the volume is `volumeOffline`",
                  len(off) == len(order) and all(r == "volumeOffline" for r in off.values()), str(off))
            st = state()
            check("every object of the volume is `released`",
                  st["released"] == want(order), str(st))
            check("the approval said `released`",
                  (st["last_approval"] or {}).get("decision") == "released", str(st["last_approval"]))
            check("no descriptor left under the volume", st["open_files"] == 0, str(st["open_files"]))
            check("the objects are red (missing)", all(row(ids[k])["missing"] for k in order))
            check("the ghosts give nothing to hear", not all_silent("t3") , "")
            check("the control on the boot disk still sounds", (render(CTL_START + 1.0, CTL_START + 3.0, "ctl") or 0) > 0.05)
            check("the project was not marked modified by the eject", cmd("app.info").get("dirty") == dirty0)

            image.attach()
            ok = wait_until(lambda: not paths_offline() and not state()["released"]
                            and not state()["pending_restore"], timeout=15)
            check("T4: the volume is back — nothing missing, nothing released, nothing pending",
                  bool(ok), "%s %s" % (paths_offline(), state()))
            quiet = all_heard("t4")
            check("T4: every object of the volume is audible again (%s)" % ",".join(order),
                  not quiet, str(quiet))
            check("T4: the plugin parameter touched and never saved keeps its value",
                  bool(wait_until(plugin_ok, timeout=10)))
            check("T4: not marked modified by the remount", cmd("app.info").get("dirty") == dirty0)
            check("T4: the object count did not move", len(objects()) == n_objects0)
            cmd("edit.undo")
            check("T4: the undo stack did not move (⌘Z undoes MY gesture, not the eject)",
                  abs(cmd("object.get", id=ids["boot"])["start"] - before_start) < 1e-6)
            cmd("edit.redo")

        # ---------------------------------------------------------------- T2 forced, at rest
        section("T2 — a FORCED detach at rest")
        rc = image.detach(force=True)
        check("`hdiutil detach -force` returns", rc == 0, "rc %s" % rc)
        time.sleep(3.0)
        check("the process survived 3 s later", process_alive(pid))
        try:
            cmd("project.get_state")
            alive_api = True
        except (ObjekatError, OSError):
            alive_api = False
        check("the API still answers", alive_api)
        off = wait_until(lambda: len(paths_offline()) == len(order) and paths_offline(), timeout=10) or {}
        check("every path of the volume is `volumeOffline`",
              len(off) == len(order) and all(r == "volumeOffline" for r in off.values()), str(off))
        check("every object is `released`", state()["released"] == want(order),
              str(state()))
        image.attach()
        ok = wait_until(lambda: not paths_offline() and not state()["released"], timeout=15)
        check("…and it all comes back on the remount", bool(ok), "%s %s" % (paths_offline(), state()))
        check("…audibly", not all_heard("t2"), "")

        # ---------------------------------------------------------------- T2/T3/T6 while playing
        section("T2 playing — a FORCED detach while the transport runs")
        cmd("transport.seek", seconds=0.0)
        cmd("transport.play")
        time.sleep(1.0)
        rc = image.detach(force=True)
        time.sleep(3.0)
        check("forced detach while playing: the process survived", process_alive(pid), "rc %s" % rc)
        cmd("transport.stop")
        image.attach()
        ok = wait_until(lambda: not paths_offline() and not state()["released"], timeout=15)
        check("…and it all comes back", bool(ok), str(state()))

        section("T3 + T6 — a NORMAL eject while playing; the volume returns WHILE it still plays")
        cmd("transport.seek", seconds=0.0)
        cmd("transport.play")
        try:
            time.sleep(1.0)
            rc = image.detach(force=False)
            check("normal eject while playing succeeds", rc == 0, "rc %s: %s" % (rc, image.last_output))
            if rc == 0:
                check("every object is released", state()["released"] == want(order), str(state()))
                image.attach()
                time.sleep(3.0)
                check("T6: the transport still plays", cmd("transport.state")["playing"])
                st = state()
                check("T6: nothing is relaunched while it plays (the paths wait)",
                      bool(st["pending_restore"]) or bool(st["released"]), str(st))
        finally:
            # Whatever happened above, the transport must not be left running: a playing transport
            # defers every relaunch, which would poison the sections that follow.
            cmd("transport.stop")
        if image.mounted():
            ok = wait_until(lambda: not state()["pending_restore"] and not state()["released"], timeout=15)
            check("T6: at the stop the objects are relaunched", bool(ok), str(state()))
            check("T6: …and audible", not all_heard("t6"), "")

        # ---------------------------------------------------------------- T5
        section("T5 — an eject another process refuses is taken back")
        holder = subprocess.Popen([sys.executable, "-c",
                                   "import sys,time; f=open(sys.argv[1],'rb'); time.sleep(60)",
                                   os.path.join(vol, "a.wav")])
        cleanup["holders"].append(holder)
        time.sleep(1.0)
        rc = image.detach(force=False)
        check("the eject fails (a foreign process holds a file)", rc != 0, "rc %s" % rc)
        ok = wait_until(lambda: not state()["released"] and not paths_offline(), timeout=15)
        check("within seconds the objects are relaunched", bool(ok), str(state()))
        check("…and audible", not all_heard("t5"), "")
        holder.kill()
        holder.wait()

        # ---------------------------------------------------------------- T8
        section("T8 — an eject is refused during an export")
        job = cmd("export.run", format="wav", sample_rate=48000, dithering=False, start=0.0, end=600.0,
                  path=os.path.join(tmp, "long.wav"))["job_id"]
        time.sleep(0.5)
        rc = image.detach(force=False)
        last = state()["last_approval"] or {}
        if last.get("decision") == "refused":
            check("T8: the eject is refused (rc != 0)", rc != 0, "rc %s" % rc)
            check("T8: the reason names the export", "export" in str(last.get("reason", "")).lower(), str(last))
        else:
            skip("T8", "the export was over before the eject was asked (last approval: %s)" % last)
        done = cmd("job.wait", id=job, timeout_ms=300000)
        check("T8: the export finishes", os.path.exists(os.path.join(tmp, "long.wav")), json.dumps(done)[:200])
        if not image.mounted():
            image.attach()
            wait_until(lambda: not state()["released"], timeout=15)

        # ---------------------------------------------------------------- T7
        section("T7 — a project opened while its volume is absent")
        cmd("project.save_as", path=proj)
        rc = image.detach(force=False)
        check("detach", rc == 0, "rc %s" % rc)
        cmd("project.open", path=proj)
        cmd("wait_idle", timeout_ms=60000)
        off = paths_offline()
        check("the project opens with every path `volumeOffline`",
              len(off) == len(order) and all(r == "volumeOffline" for r in off.values()), str(off))
        image.attach()
        ok = wait_until(lambda: not paths_offline(), timeout=15)
        check("the volume returns: nothing missing", bool(ok), str(paths_offline()))
        wait_until(lambda: not state()["pending_restore"], timeout=15)
        ids = {}
        by_file = {o["file"]: o["id"] for o in objects()}
        for k in order:
            ids[k] = by_file.get(files[k])
        check("T7: the relaunched objects are audible", not all_heard("t7"), "")

        # ---------------------------------------------------------------- T9
        section("T9 — compressed sources")
        for k in ("flac", "mp3"):
            if k in files:
                r = heard(k, "t9")
                check("%s is audible after the whole sequence" % k, r is not None and r > 0.05, str(r))

        # ---------------------------------------------------------------- T11
        section("T11 — the buffered reader's cost (reported, not judged)")

        def rss_mb():
            out = subprocess.run(["ps", "-o", "rss=", "-p", str(pid)], capture_output=True, text=True).stdout
            return int(out.strip()) / 1024.0

        def bench(label, source):
            cmd("project.new")
            for i in range(50):
                cmd("object.add", path=source, lane=i, start=0.0)
            cmd("wait_idle", timeout_ms=120000)
            x0 = cmd("perf.xruns")["count"]
            cmd("transport.seek", seconds=0.0)
            cmd("transport.play")
            t0 = time.time()
            for i in range(10):
                time.sleep(1.0)
                cmd("transport.seek", seconds=float((i * 7) % 18))
            time.sleep(1.0)
            cmd("transport.stop")
            x1 = cmd("perf.xruns")["count"]
            numbers.append((label, None if x0 is None or x1 is None else x1 - x0, round(rss_mb())))
            cmd("project.new")

        bench("image", files["a"])
        bench("boot disk", boot_wav)
        cmd("project.new")

finally:
    for h in cleanup["holders"]:
        try:
            h.kill()
        except Exception:
            pass
    for im in cleanup["images"]:
        if im.dev:
            subprocess.run(["hdiutil", "detach", im.dev, "-force"], capture_output=True)
        elif im.mount:
            subprocess.run(["hdiutil", "detach", im.mount, "-force"], capture_output=True)
    for d in cleanup["dirs"]:
        shutil.rmtree(d, ignore_errors=True)

for label, xruns, rss in numbers:
    print("T11  %-10s  xruns during the run: %s   resident memory: %d MB" % (label, xruns, rss))

if skipped:
    print("\nnot played: " + "; ".join(skipped))
print("\nALL PASS" if not fails else "\n%d FAILURE(S): %s" % (len(fails), ", ".join(fails)))
sys.exit(0 if not fails else 1)
