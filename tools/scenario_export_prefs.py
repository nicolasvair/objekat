#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Export name templates, and the export window's memory PER PROJECT (session format 41).

What this asserts, with no screen:

  A  NAMING through the API: `export.name_preview`; `export.regions` without a template names the
     files as it always did, with `{project} - {n:02} {region}` and `{region}-{format}` it names
     them by the template (` (2)` for what still collides); `export.run` in the project scope with a
     `name_template` writes that file, a regions batch writes the files it announced.
  B  ROUND TRIP: `export.prefs.set` (templates typed in FRENCH), a region unticked, `project.save`:
     the file is format 41, carries `exportPrefs` with the folder RELATIVE and the templates in
     canonical English keys; none of it marked the project modified; `project.open` gives it all back.
  C  PURGE: a region deleted leaves no id behind, and a stale id (a deleted region, an invented one)
     injected into the file is dropped at the opening and is not written back.
  D  FOLDER FALLBACK: a stored folder that is gone, or that cannot be written to, opens on the
     project folder; the stored value itself is left alone.
  E  AN OLD FILE (no `exportPrefs`, format 40): nothing stored, the window opens on the defaults,
     the project is not modified, and saving it writes format 41 and still NO `exportPrefs`.
  F  FORWARD COMPATIBILITY: an unknown field and a scope this build does not know open without an
     error; the unknown scope is ignored (whole project).
  G  TABS: two projects, two memories; each tab keeps its own settings and its own ticked boxes
     across a switch, and a switch marks nothing modified.
  I  A NEW PROJECT forgets the previous one's memory.
  H  AN EXPORT DOES NOT DIRTY THE PROJECT: `export.run {remember: true}` updates the stored prefs,
     leaves the project clean and the file on disk byte for byte as it was; saving then writes it. An
     export without `remember` writes no preference.
  J  PRIORITY, field by field: project > the app's last export > the defaults.
  K  A LONG PROJECT NAME (120 characters) is written whole — preview, regions, `export.run`, the
     queue — the only bound on a file name being 200 BYTES.
  +  a script opens no window: `CGWindowListCopyWindowInfo` on the pid is empty.

ORDER MATTERS in one instance: the app's own preferences live in memory (`--headless`), and `remember`
writes them — E (which expects the defaults) runs before H and J.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en \\
        --socket=/tmp/o.sock
    ./scenario_export_prefs.py /tmp/o.sock /tmp/trial-export-prefs

`WORKDIR` is emptied first. Exit: 0 if everything passes, 1 otherwise.
"""

import sys, os, json, time, shutil, hashlib, subprocess, copy

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 3:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
WORK = os.path.abspath(sys.argv[2])
BIP = os.path.join(HERE, "fixtures", "bip.wav")

fails = []
total = 0


def check(label, ok, detail=""):
    global total
    total += 1
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


def real(p):
    return os.path.realpath(p)


def pid_for_socket(sock_path):
    try:
        out = subprocess.check_output(["lsof", "-t", sock_path], text=True, stderr=subprocess.DEVNULL)
        pids = [int(p) for p in out.split()]
        return pids[0] if pids else None
    except Exception:
        return None


def window_count_for_pid(pid):
    try:
        import Quartz
    except ImportError:
        return None
    info = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionAll, Quartz.kCGNullWindowID)
    return sum(1 for w in info if w.get("kCGWindowOwnerPID") == pid)


def jload(path):
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def jsave(path, doc):
    with open(path, "w", encoding="utf-8") as f:
        json.dump(doc, f, indent=2, sort_keys=True, ensure_ascii=False)


def sha(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


shutil.rmtree(WORK, ignore_errors=True)
os.makedirs(WORK)

with ObjekatClient(SOCK) as c:
    def cmd(_name, **params):
        return c.send(_name, params or None)

    def refused(code, _name, **params):
        try:
            c.send(_name, params or None)
            return False, "it answered"
        except ObjekatError as e:
            return e.code == code, e.code

    def dirty():
        return cmd("app.info").get("dirty")

    def prefs():
        return cmd("export.prefs.get")

    def wait_job(r, timeout_ms=120000):
        cmd("job.wait", id=r["job_id"], timeout_ms=timeout_ms)

    def build_project(folder, name, with_regions=True):
        """A saved project of three bips, and (optionally) three regions on one row."""
        os.makedirs(folder, exist_ok=True)
        path = os.path.join(folder, name + ".objekat")
        cmd("project.new")
        cmd("project.save_as", path=path)
        for lane, start in enumerate([1.0, 3.0, 5.0]):
            cmd("object.add", path=BIP, lane=lane, start=start)
        regs = []
        if with_regions:
            lane = cmd("marker_lane.create", name="Takes")["lane"]
            for at, nm in [(0.5, "Verse"), (2.5, "Verse"), (4.5, "")]:
                regs.append(cmd("marker.add", lane=lane, at=at, duration=1.4, name=nm)["marker"])
            regs = (lane, regs)
        cmd("project.save")
        return path, regs

    info = cmd("app.info")
    check("--no-recent honoured", info.get("records_recent_projects") is False, str(info.get("records_recent_projects")))
    cmd("app.set_dialog_policy", policy="assume_yes")

    # ═════════════════════════════ A — naming through the API ═════════════════════════════
    P1DIR = os.path.join(WORK, "p1")
    P1, (LANE, (R1, R2, R3)) = build_project(P1DIR, "p1")
    PN = cmd("app.info")["project_name"]
    OUT = os.path.join(WORK, "regions-out")
    os.makedirs(OUT)
    check("A: the project is saved and clean", dirty() is False, dirty())

    pv = cmd("export.name_preview", template="{project}_{format}", format="wav")
    check("A: name_preview resolves {project}_{format}", pv["name"] == PN + "_WAV" and pv["file_name"] == PN + "_WAV.wav", pv)
    pv = cmd("export.name_preview", template="{projet} - {FORMAT} {rate} {bits}", format="wav",
             sample_rate=48000, bit_depth=16)
    check("A: aliases are accepted and rewritten to canonical keys",
          pv["canonical"] == "{project} - {format} {rate} {bits}" and pv["name"] == PN + " - WAV 48k 16", pv)
    pv = cmd("export.name_preview", template="{project}-{bits}", format="mp3")
    check("A: {bits} is empty in MP3 and its separator goes with it", pv["name"] == PN, pv)
    pv = cmd("export.name_preview", template="{foo}{project}")
    check("A: an unknown key is kept and listed", pv["unknown_keys"] == ["foo"] and pv["name"] == "{foo}" + PN, pv)

    plain = cmd("export.regions", format="wav", folder=OUT)
    check("A: export.regions with no template names each file after its region (two alike: the export refuses them)",
          [r["file_name"] for r in plain["regions"]] == ["Verse.wav", "Verse.wav", "Region 3.wav"],
          [r["file_name"] for r in plain["regions"]])
    t1 = cmd("export.regions", format="wav", folder=OUT, name_template="{projet} - {n:02} {région}")
    check("A: a template with a number and the region",
          [r["file_name"] for r in t1["regions"]] ==
          ["%s - 01 Verse.wav" % PN, "%s - 02 Verse.wav" % PN, "%s - 03 Region 3.wav" % PN]
          and t1["name_template"] == "{project} - {n:02} {region}", [r["file_name"] for r in t1["regions"]])
    t2 = cmd("export.regions", format="wav", folder=OUT, name_template="{region}-{format}")
    check("A: names that still collide are shown as they are, no (2)",
          [r["file_name"] for r in t2["regions"]] == ["Verse-WAV.wav", "Verse-WAV.wav", "Region 3-WAV.wav"],
          [r["file_name"] for r in t2["regions"]])
    check("A: the previews are read-only (project still clean)", dirty() is False)

    run = cmd("export.run", format="wav", sample_rate=44100, bit_depth=24, name_template="{project}_{format}")
    expect = os.path.join(P1DIR, PN + "_WAV.wav")
    check("A: export.run announces the file the template names",
          real(run["destination"]) == real(expect) and run.get("name_template") == "{project}_{format}", run)
    wait_job(run)
    check("A: ... and writes it", os.path.isfile(expect) and os.path.getsize(expect) > 1000)

    run = cmd("export.run", scope="regions", format="wav", sample_rate=44100, bit_depth=24, folder=OUT,
              name_template="{n:02}-{region}")
    announced = [r["file"] for r in run["regions"]]
    check("A: a regions batch announces the template's names",
          announced == ["01-Verse.wav", "02-Verse.wav", "03-Region 3.wav"], announced)
    wait_job(run)
    check("A: ... and writes them",
          all(os.path.isfile(os.path.join(OUT, f)) for f in announced), os.listdir(OUT))
    check("A: nothing above marked the project modified", dirty() is False)
    st0 = prefs()
    check("A: a script's export leaves the stored prefs alone (no remember)", st0["stored"] is None, st0["stored"])

    # ═════════════════════════════ B — the round trip ═════════════════════════════
    EXPORTS = os.path.join(P1DIR, "exports")
    os.makedirs(EXPORTS)
    r = cmd("export.prefs.set", scope="regions", format="wav", sample_rate=48000, bit_depth=16, dithering=False,
            project_name_template="{projet}_{format}", regions_name_template="{projet} - {n:02} {région}",
            folder=EXPORTS, render_in_background=True, time_field_unit="BPM")
    s = r["stored"]
    check("B: the templates are stored in canonical English keys",
          s["project_name_template"] == "{project}_{format}"
          and s["regions_name_template"] == "{project} - {n:02} {region}", s)
    check("B: export.prefs.set does not mark the project modified", dirty() is False)
    cmd("export.set_regions", action="deselect", regions=[R2])
    check("B: unticking a region does not mark it modified either", dirty() is False)
    s = prefs()["stored"]
    check("B: the unticked region is part of the stored prefs", s.get("deselected_regions") == [R2], s)
    stored_before = prefs()["stored"]
    cmd("project.save")
    check("B: saved, clean", dirty() is False)
    doc = jload(P1)
    ep = doc.get("exportPrefs", {})
    check("B: the file is format 41", doc.get("version", 0) >= 41, doc.get("version"))
    check("B: exportPrefs is in the file with the folder RELATIVE",
          ep.get("folder") == "exports", ep.get("folder"))
    check("B: ... and canonical templates",
          ep.get("projectNameTemplate") == "{project}_{format}"
          and ep.get("regionsNameTemplate") == "{project} - {n:02} {region}", ep)
    check("B: ... and the other fields",
          ep.get("scope") == "regions" and ep.get("format") == "wav" and ep.get("sampleRate") == 48000
          and ep.get("bitDepth") == 16 and ep.get("dithering") is False and ep.get("renderInBackground") is True
          and ep.get("timeFieldUnit") == "BPM" and ep.get("deselectedRegions") == [R2], ep)
    check("B: the _readme describes exportPrefs", "exportPrefs" in " ".join(doc.get("_readme", [])))

    cmd("project.open", path=P1)
    check("B: reopened clean", dirty() is False)
    r = prefs()
    check("B: the stored prefs come back identical", r["stored"] == stored_before, (r["stored"], stored_before))
    check("B: the folder is absolute in memory", os.path.isabs(r["stored"]["folder"])
          and real(r["stored"]["folder"]) == real(EXPORTS), r["stored"]["folder"])
    e = r["effective"]
    check("B: the window would open on them",
          e["scope"] == "regions" and e["format"] == "wav" and e["sample_rate"] == 48000 and e["bit_depth"] == 16
          and e["dithering"] is False and e["render_in_background"] is True and e["time_field_unit"] == "BPM"
          and real(e["folder"]) == real(EXPORTS) and e["project_name_template"] == "{project}_{format}", e)
    ticks = {x["id"]: x["selected"] for x in cmd("export.regions", format="wav", folder=OUT)["regions"]}
    check("B: the unticked region is unticked, the others ticked",
          ticks == {R1: True, R2: False, R3: True}, ticks)

    # ═════════════════════════════ C — purge ═════════════════════════════
    cmd("marker.remove", lane=LANE, marker=R2)
    s = prefs()["stored"]
    check("C: a deleted region leaves no id behind in the stored prefs", "deselected_regions" not in s, s)
    cmd("export.set_regions", action="deselect", regions=[R3])
    cmd("project.save")
    BOGUS = "11111111-2222-3333-4444-555555555555"
    doc = jload(P1)
    doc["exportPrefs"]["deselectedRegions"] = sorted([R2, R3, BOGUS])
    jsave(P1, doc)
    cmd("project.open", path=P1)
    ticks = {x["id"]: x["selected"] for x in cmd("export.regions", format="wav", folder=OUT)["regions"]}
    check("C: the opening keeps the stale ids out of the boxes", ticks == {R1: True, R3: False}, ticks)
    check("C: ... the stored prefs hold only the live one", prefs()["stored"].get("deselected_regions") == [R3],
          prefs()["stored"])
    cmd("project.save")
    check("C: ... and the next save does not write the stale ids back",
          jload(P1)["exportPrefs"].get("deselectedRegions") == [R3], jload(P1)["exportPrefs"])
    cmd("export.set_regions", action="all")

    # ═════════════════════════════ D — the folder falls back ═════════════════════════════
    check("D: with the folder in place, the window opens on it",
          real(prefs()["effective"]["folder"]) == real(EXPORTS), prefs()["effective"]["folder"])
    shutil.rmtree(EXPORTS)
    r = prefs()
    check("D: a vanished folder: the window opens on the project folder",
          real(r["effective"]["folder"]) == real(P1DIR), r["effective"]["folder"])
    check("D: ... and the stored value is left alone", real(r["stored"]["folder"]) == real(EXPORTS), r["stored"]["folder"])
    os.makedirs(EXPORTS)
    os.chmod(EXPORTS, 0o555)
    try:
        r = prefs()
        check("D: a folder that cannot be written to: the same fallback",
              real(r["effective"]["folder"]) == real(P1DIR), r["effective"]["folder"])
    finally:
        os.chmod(EXPORTS, 0o755)
    check("D: writable again: the stored folder is used again",
          real(prefs()["effective"]["folder"]) == real(EXPORTS), prefs()["effective"]["folder"])

    # ═════════════════════════════ E — an old file ═════════════════════════════
    OLD = os.path.join(P1DIR, "old.objekat")
    doc = jload(P1)
    doc.pop("exportPrefs", None)
    doc["version"] = 40
    jsave(OLD, doc)
    cmd("project.open", path=OLD)
    r = prefs()
    check("E: an old file has nothing stored", r["stored"] is None, r["stored"])
    e = r["effective"]
    check("E: the window opens on the defaults",
          e["format"] == "mp3" and e["sample_rate"] == 44100 and e["bit_depth"] == 24 and e["dithering"] is True
          and e["render_in_background"] is False and e["scope"] == "wholeProject"
          and real(e["folder"]) == real(P1DIR)
          and e["project_name_template"] == "{project}" and e["regions_name_template"] == "{project} - {region}", e)
    check("E: opening it does not mark it modified", dirty() is False)
    cmd("project.save")
    doc = jload(OLD)
    check("E: saved again: format 41 and still no exportPrefs", doc.get("version", 0) >= 41 and "exportPrefs" not in doc,
          (doc.get("version"), "exportPrefs" in doc))

    # ═════════════════════════════ F — forward compatibility ═════════════════════════════
    FWD = os.path.join(P1DIR, "forward.objekat")
    doc = jload(P1)
    doc["exportPrefs"] = {"scope": "stems", "format": "wav", "folder": "exports",
                          "aFieldOfALaterBuild": {"x": [1, 2, 3]}, "sampleRate": 96000}
    jsave(FWD, doc)
    try:
        cmd("project.open", path=FWD)
        opened = True
    except ObjekatError as ex:
        opened = False
        print("      " + str(ex))
    check("F: a scope and a field this build does not know open without an error", opened)
    r = prefs()
    check("F: what it does know is used", r["effective"]["format"] == "wav" and r["effective"]["sample_rate"] == 96000,
          r["effective"])
    check("F: the unknown scope is ignored: the whole project", r["effective"]["scope"] == "wholeProject",
          r["effective"]["scope"])

    # ═════════════════════════════ G — tabs ═════════════════════════════
    cmd("project.open", path=P1)
    cmd("export.prefs.set", clear=True, format="wav", sample_rate=96000, folder=P1DIR)
    cmd("export.set_regions", action="deselect", regions=[R3])
    tabA = [t for t in cmd("tab.list")["tabs"] if t["active"]][0]["id"]
    tabB = cmd("tab.new")["id"]
    P2DIR = os.path.join(WORK, "p2")
    os.makedirs(P2DIR)
    P2 = os.path.join(P2DIR, "p2.objekat")
    cmd("project.save_as", path=P2)
    for lane, start in enumerate([1.0, 3.0]):
        cmd("object.add", path=BIP, lane=lane, start=start)
    laneB = cmd("marker_lane.create", name="B row")["lane"]
    b1 = cmd("marker.add", lane=laneB, at=0.5, duration=1.0, name="One")["marker"]
    b2 = cmd("marker.add", lane=laneB, at=2.5, duration=1.0, name="Two")["marker"]
    cmd("project.save")
    cmd("export.prefs.set", format="mp3", sample_rate=48000, folder=P2DIR, regions_name_template="B-{region}")
    cmd("export.set_regions", action="deselect", regions=[b1])
    sB = prefs()["stored"]
    check("G: tab B has its own prefs", sB["format"] == "mp3" and sB["sample_rate"] == 48000, sB)
    cmd("tab.select", id=tabA)
    sA = prefs()["stored"]
    check("G: back on tab A: ITS prefs, not B's",
          sA["format"] == "wav" and sA["sample_rate"] == 96000 and real(sA["folder"]) == real(P1DIR)
          and "regions_name_template" not in sA, sA)
    ticksA = {x["id"]: x["selected"] for x in cmd("export.regions", format="wav")["regions"]}
    check("G: ... and its own ticked boxes", ticksA == {R1: True, R3: False}, ticksA)
    cmd("tab.select", id=tabB)
    sB2 = prefs()["stored"]
    check("G: tab B again: ITS prefs", sB2["format"] == "mp3" and sB2["regions_name_template"] == "B-{region}"
          and real(sB2["folder"]) == real(P2DIR), sB2)
    ticksB = {x["id"]: x["selected"] for x in cmd("export.regions", format="wav")["regions"]}
    check("G: ... and its own ticked boxes", ticksB == {b1: False, b2: True}, ticksB)
    tabs = {t["id"]: t["dirty"] for t in cmd("tab.list")["tabs"]}
    check("G: no switch marked a tab modified", tabs[tabA] is False and tabs[tabB] is False, tabs)
    cmd("tab.close", id=tabB, discard=True)
    check("G: back to one tab, on A", len(cmd("tab.list")["tabs"]) == 1 and prefs()["stored"]["format"] == "wav")

    # ═════════════════════════════ I — a new project ═════════════════════════════
    cmd("project.new")
    r = prefs()
    check("I: a new project has nothing stored", r["stored"] is None, r["stored"])
    check("I: ... and its boxes are empty", cmd("export.regions", format="wav")["count"] == 0)

    # ═════════════════════════════ H — an export does not dirty the project ═════════════════════════════
    cmd("project.open", path=P1)
    h0 = sha(P1)
    before = prefs()["stored"]
    run = cmd("export.run", format="wav", sample_rate=48000, bit_depth=24, name_template="{project}_h",
              remember=True)
    wait_job(run)
    check("H: the export wrote its file", os.path.isfile(os.path.join(P1DIR, PN + "_h.wav")))
    check("H: the project is not modified by it", dirty() is False)
    after = prefs()["stored"]
    check("H: the stored prefs are updated (remember)",
          after["format"] == "wav" and after["sample_rate"] == 48000 and after["bit_depth"] == 24
          and after["project_name_template"] == "{project}_h" and after["scope"] == "wholeProject"
          and after != before, (before, after))
    check("H: ... the file on disk is byte for byte what it was", sha(P1) == h0)
    run = cmd("export.run", format="mp3", sample_rate=44100, name_template="{project}_h2")
    wait_job(run)
    check("H: an export WITHOUT remember writes no preference", prefs()["stored"] == after, prefs()["stored"])
    cmd("project.save")
    ep = jload(P1).get("exportPrefs", {})
    check("H: saving writes the new prefs (the project folder as \".\")",
          ep.get("format") == "wav" and ep.get("projectNameTemplate") == "{project}_h" and ep.get("folder") == ".", ep)
    cmd("project.open", path=P1)
    check("H: ... and they come back",
          real(prefs()["stored"]["folder"]) == real(P1DIR) and prefs()["stored"]["project_name_template"] == "{project}_h")

    # ═════════════════════════════ J — priority, field by field ═════════════════════════════
    # H has just made wav / 48000 / 24 the APP's last export (its preferences live in memory).
    P3, _ = build_project(os.path.join(WORK, "p3"), "p3", with_regions=False)
    r = prefs()
    check("J: a project with no memory takes the app's last export",
          r["stored"] is None and r["effective"]["format"] == "wav" and r["effective"]["sample_rate"] == 48000,
          r["effective"])
    cmd("export.prefs.set", format="mp3")
    e = prefs()["effective"]
    check("J: the project's value wins over the app's, field by field (rate still the app's)",
          e["format"] == "mp3" and e["sample_rate"] == 48000, e)
    cmd("export.prefs.set", clear=True)
    e = prefs()["effective"]
    check("J: cleared: back on the app's last export", e["format"] == "wav" and prefs()["stored"] is None, e)
    check("J: a bad value is refused", refused("bad_params", "export.prefs.set", format="ogg")[0]
          and refused("bad_params", "export.prefs.set", scope="sideways")[0]
          and refused("bad_params", "export.prefs.set", bit_depth=20)[0])

    # ═════════════════════════════ K — a LONG project name is written whole ═════════════════════════════
    # (7 December 2026) `{project}` used to be cut to 50 characters, and a name to 100: the only bound left
    # on a file name is 200 BYTES. A project saved under a name of 120 characters keeps it in the preview,
    # in the queue and on the disk.
    LONGNAME = ("projet-tres-long-" * 8)[:120]
    check("K: the long name is 120 characters and does not end on a separator",
          len(LONGNAME) == 120 and LONGNAME[-1] == "p", LONGNAME)
    PK, (LANEK, _regsK) = build_project(os.path.join(WORK, "long"), LONGNAME)
    PNK = cmd("app.info")["project_name"]
    check("K: the project is named by the 120 characters", PNK == LONGNAME, PNK)
    pv = cmd("export.name_preview", template="{project}", format="wav")
    check("K: name_preview: {project} is whole", pv["name"] == LONGNAME and pv["file_name"] == LONGNAME + ".wav", pv)
    pv = cmd("export.name_preview", template="{project} - {region}", format="wav")
    check("K: name_preview: {project} - {region} outside the regions scope is the project, whole",
          pv["name"] == LONGNAME, pv)
    pv = cmd("export.name_preview", template="{project}{project}", format="wav")
    # The cut falls at byte 200; a separator left at the very end is then trimmed (wanted), so the name may
    # be a few bytes short. It must be EXACTLY the first 200 characters of the doubled name, minus that tail:
    # that proves nothing was cut before byte 200.
    cut200 = (LONGNAME * 2)[:200]
    check("K: the whole name is cut at 200 bytes and not before (240 characters asked)",
          pv["name"] == cut200.rstrip("-_. ") and 190 <= len(pv["name"].encode("utf-8")) <= 200
          and cut200.startswith(pv["name"]), pv["name"])
    OUTK = os.path.join(WORK, "long-regions")
    os.makedirs(OUTK)
    rk = cmd("export.regions", format="wav", folder=OUTK, name_template="{project} - {region}")
    check("K: export.regions: each region file carries the whole project name",
          [r["file_name"] for r in rk["regions"]] ==
          [LONGNAME + " - Verse.wav", LONGNAME + " - Verse.wav", LONGNAME + " - Region 3.wav"],
          [r["file_name"] for r in rk["regions"]])
    run = cmd("export.run", format="wav", sample_rate=44100, bit_depth=24, name_template="{project}")
    expectK = os.path.join(os.path.dirname(PK), LONGNAME + ".wav")
    check("K: export.run announces the whole name", real(run["destination"]) == real(expectK), run["destination"])
    wait_job(run)
    check("K: ... and the file on the disk bears it", os.path.isfile(expectK) and os.path.getsize(expectK) > 1000)
    added = cmd("export.queue.add", format="wav", sample_rate=44100, bit_depth=24, name_template="{project}-q")
    check("K: export.queue.add: the file it will write carries the whole name",
          [os.path.basename(f) for f in added["files"]] == [LONGNAME + "-q.wav"], added["files"])
    listed = cmd("export.queue.list")
    item = [i for i in listed["items"] if i["id"] == added["item_id"]]
    check("K: export.queue.list: the element's file path is whole",
          item and os.path.basename(item[0]["files"][0]["path"]) == LONGNAME + "-q.wav", item)
    cmd("export.queue.wait", id=added["item_id"], timeout_ms=120000)
    check("K: ... and the queued file is on the disk",
          os.path.isfile(os.path.join(os.path.dirname(PK), LONGNAME + "-q.wav")))
    cmd("export.queue.clear")
    # What this block wrote is cleaned: the files are in WORK (emptied at the next run), and gone now.
    shutil.rmtree(os.path.join(WORK, "long"), ignore_errors=True)
    shutil.rmtree(OUTK, ignore_errors=True)

    # ═════════════════════════════ no window ═════════════════════════════
    pid = pid_for_socket(SOCK)
    n = window_count_for_pid(pid) if pid else None
    if n is None:
        print("skip  no window on the headless pid (Quartz or the pid is not available)")
    else:
        check("no window on the headless pid", n == 0, n)

print()
print("%d assertions, %d failed" % (total, len(fails)))
if fails:
    print("FAILED:", *fails, sep="\n  ")
    sys.exit(1)
print("ALL PASS")
