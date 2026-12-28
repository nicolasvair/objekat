#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""What an export SHOWS of itself while it is being made.

Three things were added to the export on 16 September 2026, and this scenario is what can be
asserted of them with no screen:

  • a DIRECT render stays in the panel that launched it (a background one closes it), and
    `export.run` never OPENS a panel by itself — an export driven by a script must not put a
    window on the screen of whoever is working;
  • the waveform GROWS: the engine taps each rendered block, and `export.preview` says how many
    buckets have been filled. Caught mid-flight, that number is strictly between nothing and all
    of it — which is the only way to prove growth rather than a drawing made at the end;
  • the file can be LISTENED to while it is written: the render's temporary wave is a valid wave
    from end to end (Tracktion's writer rewrites its header every six seconds of audio), so
    `audible_seconds` climbs during the render and stops short of the whole — the render runs
    ahead of the flush.

The render has to LAST for any of that to be catchable, so the scenario lays a handful of objects
and renders a long range rather than the four hundred milliseconds of the fixture.

A last block uses the same re-read of the FILE for something else: what a render HEARS under a
solo. A child hanging past its group's window is cut by it — unless it is soloed DIRECTLY, in which
case the solo holds the window open (`solo.*`, `opened_windows`), and only then.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_export_preview.py /tmp/o.sock /tmp/trial/project.objekat.json

Exit: 0 if everything passes, 1 as soon as one assertion fails.
"""

import sys, os, json, time, wave, array, subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
PROJ = sys.argv[2]
BIP  = os.path.join(HERE, "fixtures", "bip.wav")
OUT  = lambda n: os.path.join(os.path.dirname(PROJ), n)

# Long enough that the render takes visible time AND crosses several of the writer's flushes
# (one every six seconds of audio).
RANGE_END = 600.0

ok, ko = 0, 0

def step(label, fn):
    global ok, ko
    try:
        r = fn()
        ok += 1
        print("  OK   %-34s %s" % (label, json.dumps(r, ensure_ascii=False)[:130]))
        return r
    except ObjekatError as e:
        ko += 1
        print("  FAIL %-34s %s" % (label, e.args[0]))
        return None

def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print("  OK   %-34s" % label)
    else:
        ko += 1
        print("  FAIL %-34s %s" % (label, detail))

def pid_for_socket(sock_path):
    try:
        out = subprocess.check_output(["lsof", "-t", sock_path], text=True,
                                      stderr=subprocess.DEVNULL)
        pids = [int(p) for p in out.split()]
        return pids[0] if pids else None
    except Exception:
        return None


def window_count_for_pid(pid):
    """Windows the process owns, off the WindowServer's list. None if Quartz is not there."""
    try:
        import Quartz
    except ImportError:
        return None
    info = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionAll, Quartz.kCGNullWindowID)
    return sum(1 for w in info if w.get("kCGWindowOwnerPID") == pid)


def wav_peak(path):
    """The loudest sample of a WAV, in 0…1. Re-reading the FILE is the only way to tell whether
    the peaks the panel draws come from the sound or from somewhere else — 24 bits is read by
    hand, `wave` hands the bytes over as they are (@see the CLI's own 24-bit caution)."""
    with wave.open(path, "rb") as w:
        sw, raw = w.getsampwidth(), w.readframes(w.getnframes())
    if sw == 2:
        a = array.array("h"); a.frombytes(raw)
        return max(abs(v) for v in a) / 32768.0 if len(a) else 0.0
    if sw == 3:
        peak = 0
        for i in range(0, len(raw) - 2, 3):
            v = abs(int.from_bytes(raw[i:i + 3], "little", signed=True))
            if v > peak: peak = v
        return peak / 8388608.0
    raise RuntimeError("unexpected sample width: %d" % sw)


with ObjekatClient(SOCK) as c:
    c.send("app.set_dialog_policy", {"policy": "assume_yes"})
    c.send("project.new")
    c.send("project.save_as", {"path": PROJ})

    # Material spread over the range: a render of pure silence would be over before the first
    # poll, and a waveform of nothing proves nothing about the peaks.
    for lane in range(4):
        for k in range(6):
            c.send("object.add", {"path": BIP, "lane": lane, "start": 20.0 * k + 3.0 * lane})

    # --- no job at all
    try:
        c.send("export.preview")
        check("preview refuses with no job", False, "it answered")
    except ObjekatError as e:
        check("preview refuses with no job", e.code == "invalid_state", e.code)

    # --- the panel is KEPT, never opened
    st = step("status, panel closed", lambda: c.send("export.status"))
    check("panel closed at rest", st and st.get("panel_open") is False, st)
    check("and not visible either", st and st.get("panel_visible") is False, st)

    r = step("run, no panel open", lambda: c.send("export.run", {
        "format": "wav", "sample_rate": 44100,
        "start": 0.0, "end": 2.0, "path": OUT("quiet.wav")}))
    st = c.send("export.status")
    check("a script opens no panel", st.get("panel_open") is False, st)
    if r:
        step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000}))
        # The peaks come from the ENGINE's tap on the render, the file from the writer beside it.
        # If the two agree on the loudest sample, what the panel draws really is what was written.
        q = step("preview, short render", lambda: c.send("export.preview"))
        if q:
            f = wav_peak(OUT("quiet.wav"))
            check("the peaks ARE the file",
                  abs(q["peak_amplitude"] - f) < 0.01,
                  "tap %.4f vs file %.4f" % (q["peak_amplitude"], f))

    # --- a direct render KEEPS the panel it was launched from
    step("panel open", lambda: c.send("export.panel", {"open": True}))
    r = step("run direct, panel open", lambda: c.send("export.run", {
        "format": "wav", "sample_rate": 44100, "background": False,
        "start": 0.0, "end": RANGE_END, "path": OUT("long.wav")}))

    # --- and this is where the growth is caught, mid-render
    samples = []
    if r:
        deadline = time.time() + 120
        while time.time() < deadline:
            st = c.send("export.status")
            if not st.get("running"):
                break
            try:
                samples.append((st, c.send("export.preview")))
            except ObjekatError:
                break
            time.sleep(0.05)
        step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000}))

    print("  ..   %d samples taken while rendering" % len(samples))
    check("caught it mid-render", len(samples) >= 2, "%d samples" % len(samples))

    mid = [p for _, p in samples]
    if mid:
        total = mid[0]["peaks_total"]
        filled = [p["peaks_filled"] for p in mid]
        check("panel held through the render",
              all(s.get("panel_open") is True for s, _ in samples),
              [s.get("panel_open") for s, _ in samples][:8])
        check("the waveform GROWS",
              any(0 < f < total for f in filled),
              "filled=%s total=%s" % (filled[:8], total))
        check("and never goes back",
              all(b >= a for a, b in zip(filled, filled[1:])),
              filled[:16])
        # The engine's tap is only remade when the render is really launched, and only zeroed
        # when its graph is built: read in between, it holds the PREVIOUS export's peaks, whole.
        # Nothing of this render exists while it prepares, and nothing must be reported.
        prep = [p["peaks_filled"] for s, p in samples if s.get("phase") == "preparing"]
        check("nothing shown while preparing", all(f == 0 for f in prep), prep[:8])
        audible = [p["audible_seconds"] for p in mid]
        check("something is audible before the end",
              any(0 < a < RANGE_END for a in audible),
              "audible=%s" % audible[:8])
        check("the listening never runs past the render",
              all(a <= RANGE_END + 0.5 for a in audible), audible[:8])
        # The two numbers are deliberately different: the render runs ahead of the writer's flush.
        check("the flush lags the render",
              any(p["audible_seconds"] < p["peaks_filled"] / total * RANGE_END - 0.5
                  for p in mid),
              [(p["audible_seconds"], p["peaks_filled"]) for p in mid[:6]])

    # --- once it is done
    done = step("preview, finished", lambda: c.send("export.preview"))
    if done:
        check("every bucket filled",
              done["peaks_filled"] == done["peaks_total"],
              "%s / %s" % (done["peaks_filled"], done["peaks_total"]))
        check("real signal in the peaks", done["peak_amplitude"] > 0.001, done["peak_amplitude"])
        check("the listening follows the final file",
              done["source"] == OUT("long.wav"), done["source"])
        check("the whole file is audible",
              abs(done["audible_seconds"] - RANGE_END) < 1.0, done["audible_seconds"])
        check("range remembered", abs(done["rendered_duration"] - RANGE_END) < 0.01,
              done["rendered_duration"])
    st = c.send("export.status")
    check("the panel keeps the result", st.get("panel_open") is True, st)
    # `panel_open` is a STATE; `panel_visible` is the screen. This scenario runs --headless, where
    # `export.panel` sets the one and no window can ever show it.
    check("headless: open is a state, not a window", st.get("panel_visible") is False, st)

    # --- the listening goes out on OBJEKAT's own card, not the system's default output.
    #     `output_device` is read back from the listening engine's AudioUnit, `audio.status.device`
    #     is what the engine really opened: the two must name the same card. Only meaningful when
    #     a device IS open — a `--no-audio` instance has nothing to compare against — and the
    #     `listen` half really PLAYS for a moment, which is why it lives behind the same test.
    au = c.send("audio.status")
    if au.get("running") and au.get("device"):
        q = step("preview, output device", lambda: c.send("export.preview"))
        check("output_device == audio.status device",
              q and q.get("output_device") == au["device"],
              "%r vs %r" % (q and q.get("output_device"), au["device"]))
        q = step("listen on", lambda: c.send("export.preview", {"listen": True}))
        check("listening while reading the device", q and q.get("listening") is True, q)
        check("still OBJEKAT's card while playing",
              q and q.get("output_device") == au["device"],
              "%r vs %r" % (q and q.get("output_device"), au["device"]))
        step("listen off", lambda: c.send("export.preview", {"listen": False}))
        q = c.send("export.preview")
        check("listening stopped", q.get("listening") is False, q)
    else:
        print("  ..   output device block skipped: no audio device open (audio.status running=%s)"
              % au.get("running"))

    # --- the peaks are the SOUND and not a decoration: the same project, rendered over a stretch
    #     where nothing plays, must give a flat waveform.
    r = step("run over silence", lambda: c.send("export.run", {
        "format": "wav", "sample_rate": 44100,
        "start": 300.0, "end": 310.0, "path": OUT("silence.wav")}))
    if r:
        step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000}))
        q = step("preview, silence", lambda: c.send("export.preview"))
        check("a silent render draws flat", q and q["peak_amplitude"] < 0.0001,
              q and q["peak_amplitude"])

    # --- a background render hands over to the strip
    r = step("run background", lambda: c.send("export.run", {
        "format": "wav", "sample_rate": 44100, "background": True,
        "start": 0.0, "end": 2.0, "path": OUT("bg.wav")}))
    st = c.send("export.status")
    check("the panel gives way", st.get("panel_open") is False, st)
    if r:
        step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000}))

    # --- the strip's "Show" button, through its API door (L5): a background render closes the
    #     panel by design, and `export.panel {open:true}` brings it back ONTO the running job —
    #     never a fresh export's settings, never the "already running" refusal. On a headless
    #     instance the flag is state and nothing else: no window may appear.
    r = step("run background, long", lambda: c.send("export.run", {
        "format": "wav", "sample_rate": 44100, "background": True,
        "start": 0.0, "end": RANGE_END, "path": OUT("bg_long.wav")}))
    if r:
        st = c.send("export.status")
        origin = st.get("project_name")
        check("export.status names the project it was launched from",
              isinstance(origin, str) and origin != "", st)
        check("the panel is closed under a background render", st.get("panel_open") is False, st)
        # Past `.preparing`, so the clone is made and the render has its own Edit.
        deadline = time.time() + 30
        while time.time() < deadline and c.send("export.status").get("phase") == "preparing":
            time.sleep(0.02)
        pid = pid_for_socket(SOCK)
        p = step("export.panel open, job running", lambda: c.send("export.panel", {"open": True}))
        check("the panel came back", p and p.get("open") is True, p)
        st = c.send("export.status")
        check("panel_open reads true, the job still running",
              st.get("panel_open") is True and st.get("running") is True, st)
        check("headless: panel_visible stays false", st.get("panel_visible") is False, st)
        check("the job's project_name is unchanged", st.get("project_name") == origin, st)
        if pid is not None:
            wc = window_count_for_pid(pid)
            check("no window on the headless pid", wc in (0, None), wc)
        step("export.panel close", lambda: c.send("export.panel", {"open": False}))
        check("closing it leaves the strip", c.send("export.status").get("panel_open") is False)
        step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 120000}))

    # --- a DIRECT solo is heard past its group's window (25 September 2026).
    #     A group's window is a frame laid over absolute positions, so a child can hang outside it,
    #     where the window cuts it. Soloing that child — from the caret's row or the selection —
    #     used to give silence: the one gesture meaning "I want to hear THIS" answered nothing. The
    #     solo now holds the windows on its path open (engine side only), and the file is what says
    #     whether the ENGINE followed rather than the model alone. Far from everything above
    #     (t = 400 s, lanes 6-7), undithered so that a silence reads as zero and not as noise.
    def render_peak(label, start, end, name):
        r = step(label, lambda: c.send("export.run", {
            "format": "wav", "sample_rate": 44100, "dithering": False,
            "start": start, "end": end, "path": OUT(name)}))
        if not r:
            return None
        step("  job.wait", lambda: c.send("job.wait", {"id": r["job_id"], "timeout_ms": 60000}))
        return wav_peak(OUT(name))

    SILENT, HEARD = 0.001, 0.01          # the bip peaks at ~0.55; -96 dB of it is ~1e-5
    x = c.send("object.add", {"path": BIP, "lane": 6, "start": 400.0})["id"]
    y = c.send("object.add", {"path": BIP, "lane": 7, "start": 401.0})["id"]
    g = c.send("group.create", {"ids": [x, y]})["id"]
    # The window shrinks to [400, 400.6]: `x` inside, `y` (401.0-401.4) wholly outside it.
    c.send("object.set_duration", {"id": g, "duration": 0.6})

    pk = render_peak("solo: no solo, y outside", 401.0, 401.4, "solo_none_y.wav")
    check("the window cuts what hangs past it", pk is not None and pk < SILENT, pk)

    c.send("debug.export_keeps_solo", {"on": True})   # a file ignores the solo (S-EXP-04): this is how it is heard
    s = step("solo.set y", lambda: c.send("solo.set", {"ids": [y]}))
    check("y is a confirmed root", s and s["confirmed"] == [y], s)
    check("the solo holds the group's window open",
          s and s["opened_windows"] == [g], s and s["opened_windows"])
    pk = render_peak("solo: y soloed, y outside", 401.0, 401.4, "solo_y_y.wav")
    check("a soloed child is HEARD past its window", pk is not None and pk > HEARD, pk)
    pk = render_peak("solo: y soloed, x inside", 400.0, 400.4, "solo_y_x.wav")
    check("its neighbour stays silenced", pk is not None and pk < SILENT, pk)
    o = c.send("object.get", {"id": g})
    check("the MODEL's window is untouched", abs(o["duration"] - 0.6) < 1e-9, o.get("duration"))

    # Soloing the GROUP itself is asking to hear it as it is: an inherited solo opens nothing.
    step("solo.set y off", lambda: c.send("solo.set", {"ids": [y], "on": False}))
    s = step("solo.set g", lambda: c.send("solo.set", {"ids": [g]}))
    check("a soloed group keeps its own window", s and s["opened_windows"] == [], s)
    pk = render_peak("solo: g soloed, y outside", 401.0, 401.4, "solo_g_y.wav")
    check("so what hangs past it stays cut", pk is not None and pk < SILENT, pk)

    # And the window closes again with the solo.
    s = step("solo.clear", lambda: c.send("solo.clear"))
    check("nothing soloed, nothing held open",
          s and s["active"] is False and s["opened_windows"] == [], s)
    pk = render_peak("solo: cleared, y outside", 401.0, 401.4, "solo_clear_y.wav")
    check("the window cuts again once the solo is off", pk is not None and pk < SILENT, pk)
    pk = render_peak("solo: cleared, x inside", 400.0, 400.4, "solo_clear_x.wav")
    check("and the neighbour is back", pk is not None and pk > HEARD, pk)

    step("panel close", lambda: c.send("export.panel", {"open": False}))
    step("app.dialogs", lambda: c.send("app.dialogs"))

print("\n=== %d OK, %d FAILED ===" % (ok, ko))
sys.exit(1 if ko else 0)
