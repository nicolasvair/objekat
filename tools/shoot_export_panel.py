#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Photographs the export window in the states the redesign has to be judged in — for a HUMAN to look at.

This is not a test: nothing is asserted about the pictures, and nothing here replaces looking at the
window with one's own eyes (the layout, the widths, the transitions, the drag, the chips and the focus
are only ever really seen live). It is the way to bring back, in one run, a set of pictures to compare
from one build to the next, in the light AND the dark appearance.

It needs a REAL window: a UI instance (NOT `--headless`), with `--api`. Everything is written under the
folder given, one PNG per state and appearance, plus a `shots.txt` listing them with the size the sheet
had (the 600 pt / 940 pt widths are read there, not guessed).

    objekat.app/Contents/MacOS/objekat --api --no-recent --language=en --socket=/tmp/o.sock
    ./shoot_export_panel.py /tmp/o.sock /tmp/export-shots

Which `view.snapshot` it uses: `region: "sheet"` with `method: "cache"` (the sheet's own content view,
`cacheDisplay`, wherever it sits on the screen) and `appearance: "light" | "dark"` (DEBUG builds only).
If a picture comes back blank (`dominant_fraction` near 1 in `shots.txt`), try `--method=layer`.

States, in order:
  idle           whole project, nothing queued (the 600 pt window)
  inout          IN–OUT scope, the unit set to BPM
  regions        the Regions scope, five regions, one unticked, a duplicate name and an empty one
  template       an unknown {key} in the template (orange border and line)
  queue-paused   three elements waiting in a PAUSED queue (the 940 pt window, nothing rendering)
  queue-running  the queue resumed: one element rendering (its waveform at the head of the column)
  direct         a direct render under way, the settings greyed (long material, so it can be caught)

The project is built in `<folder>/proj`, with generated material (a bip repeated on several lanes).
"""

import sys, os, time, shutil

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

args = [a for a in sys.argv[1:] if not a.startswith("--")]
opts = dict(a[2:].split("=", 1) for a in sys.argv[1:] if a.startswith("--") and "=" in a)
if len(args) != 2:
    print(__doc__)
    sys.exit(2)

SOCK = args[0]
OUT = os.path.abspath(args[1])
METHOD = opts.get("method", "cache")
BIP = os.path.join(HERE, "fixtures", "bip.wav")
PROJ_DIR = os.path.join(OUT, "proj")
EXPORT_DIR = os.path.join(OUT, "exports")

shutil.rmtree(OUT, ignore_errors=True)
os.makedirs(PROJ_DIR)
os.makedirs(EXPORT_DIR)

lines = []

with ObjekatClient(SOCK) as c:
    def cmd(_name, **params):
        return c.send(_name, params or None)

    def settle(seconds=0.6):
        """A redraw that has not landed is not in the picture."""
        try:
            cmd("wait_idle", timeout_ms=5000)
        except ObjekatError:
            pass
        time.sleep(seconds)

    def shoot(state):
        for appearance in ("light", "dark"):
            path = os.path.join(OUT, "%s-%s.png" % (state, appearance))
            try:
                r = cmd("view.snapshot", path=path, method=METHOD, region="sheet", appearance=appearance)
                lines.append("%-14s %-5s %5.0f x %-5.0f pt  distinct=%s dominant=%s  %s" % (
                    state, appearance, r["points_w"], r["points_h"], r["distinct_colors"],
                    r["dominant_fraction"], path))
            except ObjekatError as e:
                lines.append("%-14s %-5s FAILED %s" % (state, appearance, e))
                print("FAILED", state, appearance, e)
            print(lines[-1])

    cmd("app.set_dialog_policy", policy="assume_yes")

    # ── the project ────────────────────────────────────────────────────────────────────────────
    cmd("project.new")
    cmd("project.save_as", path=os.path.join(PROJ_DIR, "Shoot.objekat"))
    for lane, start in enumerate([1.0, 3.0, 5.0, 7.0, 9.0]):
        cmd("object.add", path=BIP, lane=lane, start=start)
    cmd("export.prefs.set", clear=True, format="wav", sample_rate=48000, bit_depth=24, folder=EXPORT_DIR)
    cmd("export.queue.clear")
    cmd("export.panel", open=False)

    # ── 1. idle ────────────────────────────────────────────────────────────────────────────────
    cmd("export.panel", open=True)
    settle()
    if not cmd("export.status").get("panel_visible"):
        print("The export window is not showing: this needs a UI instance (no --headless).")
        sys.exit(2)
    shoot("idle")

    # ── 2. IN–OUT, in BPM (the markers are laid by a short export that asks for them) ──────────
    cmd("export.panel", open=False)
    r = cmd("export.run", range="inout", start=1.0, end=4.0, set_markers=True, format="wav",
            path=os.path.join(EXPORT_DIR, "markers.wav"))
    cmd("job.wait", id=r["job_id"], timeout_ms=60000)
    cmd("export.prefs.set", scope="inout", time_field_unit="bpm")
    cmd("export.panel", open=True)
    settle()
    shoot("inout")

    # ── 3. regions ─────────────────────────────────────────────────────────────────────────────
    cmd("export.panel", open=False)
    lane_a = cmd("marker_lane.create", name="Takes")["lane"]
    lane_b = cmd("marker_lane.create", name="Sections")["lane"]
    r1 = cmd("marker.add", lane=lane_a, at=0.5, duration=1.4, name="Verse")["marker"]
    cmd("marker.add", lane=lane_a, at=2.5, duration=1.4, name="Verse")
    cmd("marker.add", lane=lane_a, at=4.5, duration=1.4, name="")
    cmd("marker.add", lane=lane_b, at=6.5, duration=1.5, name="Chorus")
    cmd("marker.add", lane=lane_b, at=8.5, duration=1.5, name="Outro")
    cmd("export.set_regions", action="deselect", regions=[r1])
    cmd("export.prefs.set", scope="regions")
    cmd("export.panel", open=True)
    settle()
    shoot("regions")

    # ── 4. an unknown key in the template ──────────────────────────────────────────────────────
    cmd("export.panel", open=False)
    cmd("export.prefs.set", scope="project", project_name_template="{project} {take} {date}")
    cmd("export.panel", open=True)
    settle()
    shoot("template")
    cmd("export.panel", open=False)
    cmd("export.prefs.set", project_name_template="{project}", scope="project")

    # ── 5. a paused queue with three elements ──────────────────────────────────────────────────
    cmd("export.queue.pause")
    for n in range(3):
        cmd("export.queue.add", path=os.path.join(EXPORT_DIR, "Queued %d.wav" % (n + 1)), format="wav",
            sample_rate=48000, bit_depth=24)
    cmd("export.panel", open=True)
    settle()
    shoot("queue-paused")

    # ── 6. the queue running: one element rendering ────────────────────────────────────────────
    cmd("export.queue.resume")
    time.sleep(0.8)
    settle(0.2)
    shoot("queue-running")
    try:
        cmd("export.queue.wait", timeout_ms=120000)
    except ObjekatError:
        pass
    cmd("export.queue.clear")

    # ── 7. a direct render under way, the settings greyed ──────────────────────────────────────
    # The material is stretched to make the render last long enough to be caught.
    for lane in range(5, 40):
        cmd("object.add", path=BIP, lane=lane, start=1.0 + lane * 0.5)
    cmd("export.prefs.set", scope="project", format="wav", sample_rate=96000)
    cmd("export.panel", open=True)
    settle(0.2)
    cmd("export.run", range="project", format="wav", sample_rate=96000, bit_depth=24,
        path=os.path.join(EXPORT_DIR, "Direct.wav"), background=False)
    time.sleep(0.8)
    shoot("direct")
    try:
        cmd("export.cancel")
    except ObjekatError:
        pass
    cmd("export.panel", open=False)

with open(os.path.join(OUT, "shots.txt"), "w") as f:
    f.write("\n".join(lines) + "\n")
print("\n%d pictures listed in %s" % (len(lines), os.path.join(OUT, "shots.txt")))
