#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A regions export in the background, the scope the window opens on, and the journal's RENDU lines.

What this asserts, with no screen:

  A  REGIONS IN THE BACKGROUND render from ONE copy frozen at the launch. Three regions are exported once
     as a reference; then again while, during region 1, the project is edited, another tab is made and
     selected and a new project is laid there: the tab switch is accepted, the three files have the
     reference's `data` chunk bit for bit, the project name stays the launching one's, no frozen copy
     survives. The same batch cancelled half-way leaves no working file and no copy either. A DIRECT
     batch still refuses the switch.
  B1 The window opens on the WHOLE project although a loop zone is laid, unless this project stored
     "in-out" (which, with no zone, still falls back on the whole project).
  B2 The window brought back from another tab while the render runs offers THAT tab's settings.
  B3 (only with a third argument, the instance's `--diag-dir`) each render has its two RENDU lines, the
     end one carrying the file's real length.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en \\
        --diag-log --diag-dir=/tmp/diag --socket=/tmp/o.sock
    ./scenario_export_background.py /tmp/o.sock /tmp/trial-bg /tmp/diag

A DEBUG build (B1 lays its zone with `debug.transport_loop`). Exit: 0 if everything passes, 1 otherwise.
"""

import sys, os, glob, time, struct, hashlib, shutil, wave, array, math

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) not in (3, 4):
    print(__doc__)
    sys.exit(2)

SOCK, WORK = sys.argv[1], os.path.abspath(sys.argv[2])
DIAG = sys.argv[3] if len(sys.argv) == 4 else None
fails = []


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


def dhash(path):
    """Hash of the `data` chunk (the `bext` chunk carries a date)."""
    with open(path, "rb") as f:
        b = f.read()
    i = 12
    while i + 8 <= len(b):
        size = struct.unpack("<I", b[i + 4:i + 8])[0]
        if b[i:i + 4] == b"data":
            return hashlib.sha256(b[i + 8:i + 8 + size]).hexdigest()
        i += 8 + size + (size & 1)
    raise RuntimeError("no data chunk in %s" % path)


def leftovers(folder):
    return [f for f in os.listdir(folder) if f.startswith(".objekat-export")]


shutil.rmtree(WORK, ignore_errors=True)
os.makedirs(WORK)
SECONDS = 48
LONG = os.path.join(WORK, "long.wav")
with wave.open(LONG, "wb") as w:            # a tone whose level climbs: a shifted region does not hash alike
    w.setnchannels(2); w.setsampwidth(2); w.setframerate(48000)
    for s in range(SECONDS):
        g = 2000 + 300 * s
        w.writeframes(array.array("h", [int(g * math.sin(2 * math.pi * 220 * (i // 2) / 48000))
                                        for i in range(96000)]).tobytes())

with ObjekatClient(SOCK) as c:
    def cmd(_name, **params):
        return c.send(_name, params or None)

    def active_tab():
        return [t for t in cmd("tab.list")["tabs"] if t["active"]][0]["id"]

    def copies():
        return cmd("export.queue.list")["snapshot_count"]

    def run(folder, background=True, **extra):
        os.makedirs(folder, exist_ok=True)
        return cmd("export.run", scope="regions", folder=folder, format="wav", sample_rate=96000, bit_depth=24,
                   dithering=False, background=background, **extra)["job_id"]

    def until_rendering(timeout=30):
        t0 = time.time()
        while time.time() - t0 < timeout:
            st = cmd("export.status")
            if st.get("phase") == "rendering":
                return st
            time.sleep(0.01)
        return cmd("export.status")

    cmd("app.set_dialog_policy", policy="assume_yes")
    cmd("project.new")
    cmd("project.save_as", path=os.path.join(WORK, "A", "A.objekat"))
    obj = cmd("object.add", path=LONG, lane=0, start=0.0)["id"]
    for ident in ("reverb", "delay"):
        cmd("plugin.add", host=obj, identifier=ident)
    for i in range(3):
        cmd("marker.add", at=i * 15.0, duration=12.0, name="R%d" % (i + 1))
    tab_a = active_tab()
    check("setup: three regions", len(cmd("export.regions")["regions"]) == 3)

    # ═════════ A — the batch renders from one frozen copy
    REF, OUT = os.path.join(WORK, "ref"), os.path.join(WORK, "out")
    cmd("job.wait", id=run(REF), timeout_ms=600000)
    names = sorted(os.listdir(REF))
    check("A: reference, three files", len(names) == 3, names)
    ref = {n: dhash(os.path.join(REF, n)) for n in names}
    check("A: the three regions differ", len(set(ref.values())) == 3)

    job = run(OUT)
    st = until_rendering()
    check("A: one frozen copy for the whole batch", copies() == 1, copies())
    cmd("object.set_gain", ids=[obj], db=-12)
    cmd("object.move", id=obj, start=3.0)
    tab_b = None
    try:
        tab_b = cmd("tab.new")["id"]
        during = cmd("export.status")
        check("A: a new tab is accepted during region 1",
              during["batch"]["active"] and during["batch"]["current"] == 1, during.get("batch"))
        cmd("object.add", path=LONG, lane=0, start=1.0)
    except ObjekatError as e:
        check("A: a new tab is accepted during region 1", False, e)
    t0 = time.time()
    while cmd("export.status").get("batch", {}).get("current") == 1 and time.time() - t0 < 120:
        time.sleep(0.05)
    if tab_b:
        cmd("tab.select", id=tab_a); cmd("tab.select", id=tab_b)
        st = cmd("export.status")
        check("A: tabs switch during region 2 or 3, the render goes on", st["batch"]["active"], st.get("batch"))
        check("A: the project name is the launching one's", st["project_name"] == "A", st["project_name"])
    cmd("job.wait", id=job, timeout_ms=600000)
    got = {n: dhash(os.path.join(OUT, n)) for n in sorted(os.listdir(OUT))}
    check("A: the three files are the reference's, bit for bit", got == ref, (sorted(got), names))
    check("A: the frozen copy is released", copies() == 0, copies())

    cmd("tab.select", id=tab_a)
    OUT2 = os.path.join(WORK, "edited")
    cmd("job.wait", id=run(OUT2), timeout_ms=600000)
    check("A: (guard) an export made NOW differs from the reference",
          all(dhash(os.path.join(OUT2, n)) != ref[n] for n in names))

    OUT3 = os.path.join(WORK, "cancelled")
    job = run(OUT3); until_rendering(); cmd("export.cancel")
    cmd("job.wait", id=job, timeout_ms=60000)
    check("A: cancelled: nothing left behind", os.listdir(OUT3) == [] and copies() == 0,
          (os.listdir(OUT3), copies()))

    OUT4 = os.path.join(WORK, "direct")
    job = run(OUT4, background=False); until_rendering()
    try:
        cmd("tab.select", id=tab_b)
        check("A: a DIRECT batch still refuses a switch", False, "accepted")
    except ObjekatError as e:
        check("A: a DIRECT batch still refuses a switch", e.code == "invalid_state", e.code)
    cmd("export.cancel"); cmd("job.wait", id=job, timeout_ms=60000)

    # ═════════ B2 — the window brought back from another tab
    cmd("export.prefs.set", scope="regions", folder=OUT)
    job = run(os.path.join(WORK, "b2")); until_rendering()
    cmd("export.panel", open=True)
    cmd("export.panel", open=False)
    cmd("tab.select", id=tab_b)
    cmd("export.panel", open=True)
    there = cmd("export.status")
    eff = cmd("export.prefs.get")["effective"]
    check("B2: still rendering", there["running"] is True, there.get("phase"))
    check("B2: from the other tab, the window offers THAT tab's settings",
          there["panel_settings"]["scope"] == "wholeProject" and there["panel_settings"]["folder"] == eff["folder"],
          (there["panel_settings"], eff))
    cmd("export.cancel"); cmd("job.wait", id=job, timeout_ms=60000)
    cmd("export.panel", open=False)

    # ═════════ B1 — the scope the window opens on
    def scope():
        return cmd("export.prefs.get")["effective"]["scope"]
    check("B1: nothing stored, no zone: whole project", scope() == "wholeProject", scope())
    cmd("debug.transport_loop", start=5.0, end=10.0, enabled=True)
    check("B1: nothing stored, a loop laid: whole project", scope() == "wholeProject", scope())
    cmd("export.prefs.set", scope="inout")
    check("B1: in-out stored, a loop laid: in-out", scope() == "inOut", scope())
    cmd("project.new")
    cmd("object.add", path=LONG, lane=0, start=0.0)
    cmd("export.prefs.set", scope="inout")
    check("B1: in-out stored, no zone: whole project", scope() == "wholeProject", scope())

    # ═════════ B3 — the journal
    if DIAG:
        time.sleep(1)
        lines = [l for p in glob.glob(os.path.join(DIAG, "sessions", "*.log")) for l in open(p, encoding="utf-8")
                 if " RENDU " in l]
        check("B3: a start line says scope, range and source",
              any("début « R1.wav »" in l and "portée=regions région 1/3" in l and "(12.000 s)" in l
                  and "source=copie figée" in l for l in lines), lines[:3])
        check("B3: an end line gives the real length",
              any("fin « R1.wav »" in l and "durée=12.000 s (demandée 12.000 s)" in l and "ÉCART" not in l
                  for l in lines), lines[:4])
        check("B3: a cancel is said", any("annulé" in l for l in lines))

print("\n%s" % ("ALL PASS" if not fails else "%d FAILED: %s" % (len(fails), "; ".join(fails))))
sys.exit(1 if fails else 0)
