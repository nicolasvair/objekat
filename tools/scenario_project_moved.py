#!/usr/bin/env python3
"""The project folder moved, renamed or deleted in the Finder while the project is open: the project
follows it, and a save never makes the folder again at the old place.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en --socket=/tmp/o.sock
    ./scenario_project_moved.py /tmp/o.sock
"""
import array, math, os, shutil, sys, tempfile, time, wave
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient, ObjekatError

R = os.path.realpath(tempfile.mkdtemp(prefix="objekat-moved-"))
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  -> %s" % (detail,)))
    ok or fails.append(label)


def make_wav(path, freq, seconds=4):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    s = array.array("h", (int(9000 * i / (48000 * seconds) * math.sin(2 * math.pi * freq * i / 48000))
                          for i in range(48000 * seconds)))
    with wave.open(path, "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000); w.writeframes(s.tobytes())


def levels(path):
    """RMS of each half second."""
    with wave.open(path, "rb") as w:
        n, width, rate, ch = w.getnframes(), w.getsampwidth(), w.getframerate(), w.getnchannels()
        raw = w.readframes(n)
    step = rate // 2 * ch * width
    out = []
    for k in range(0, len(raw) - step + 1, step):
        b = raw[k:k + step]
        v = [int.from_bytes(b[i:i + width], "little", signed=True) / 2 ** (8 * width - 1)
             for i in range(0, len(b), width * 7)]
        out.append(math.sqrt(sum(x * x for x in v) / len(v)))
    return out


with ObjekatClient(sys.argv[1], timeout=60) as c:
    def cmd(name, **p): return c.send(name, p or None)
    def idle(): cmd("wait_idle", timeout_ms=30000)
    def refused(name, **p):
        try: cmd(name, **p); return None
        except ObjekatError as e: return str(e)
    def paths(): return [o["file"] for o in cmd("object.list")["objects"] if o.get("file")]
    def missing(): return cmd("project.missing_files")
    def nothing_missing():
        return cmd("project.rescan_missing")["path_count"] == 0
    def project_path(): return cmd("app.info")["project_path"]
    def under(p, folder): return os.path.realpath(p).startswith(folder + "/")
    def render(tag):
        out = "%s/%s.wav" % (R, tag)
        cmd("export.run", path=out, format="wav", bit_depth=24, sample_rate=48000); idle()
        end = time.time() + 25
        while time.time() < end and not os.path.exists(out): time.sleep(.2)
        return levels(out) if os.path.exists(out) else None

    def build(name):
        d = "%s/%s" % (R, name)
        cmd("project.new", discard=True); cmd("project.save_as", path="%s/%s.objekat" % (d, name))
        ids = {}
        make_wav(d + "/samples/sources/in.wav", 330)
        make_wav(d + "/samples/sources/rev.wav", 220)
        make_wav(R + "/ext.wav", 550)
        ids["in"] = cmd("object.add", path=d + "/samples/sources/in.wav", lane=0, start=0.0)["id"]
        ids["rev"] = cmd("object.add", path=d + "/samples/sources/rev.wav", lane=1, start=4.0)["id"]
        cmd("object.set_reversed", id=ids["rev"], reversed=True)
        ids["ext"] = cmd("object.add", path=R + "/ext.wav", lane=2, start=8.0)["id"]
        ids["speed"] = cmd("object.add", path=d + "/samples/sources/in.wav", lane=3, start=12.0)["id"]
        cmd("object.set_speed", id=ids["speed"], ratio=2.0)
        ids["cons"] = cmd("object.add", path=d + "/samples/sources/in.wav", lane=4, start=15.0)["id"]
        cmd("consolidate.make", id=ids["cons"]); idle()
        cmd("project.save"); idle()
        return d, ids

    def moved_ok(label, old, new, name):
        check(label + ": nothing at the old place", not os.path.exists(old))
        check(label + ": the project names its new place", project_path() and under(project_path(), new), project_path())
        inside = [p for p in paths() if not p.endswith("ext.wav")]
        check(label + ": every file inside follows", len(inside) >= 3 and all(under(p, new) and os.path.exists(p) for p in inside), inside)
        check(label + ": the outside file is left alone", any(os.path.realpath(p) == R + "/ext.wav" for p in paths()), paths())
        check(label + ": nothing missing", nothing_missing(), missing())
        cmd("project.open", path="%s/%s.objekat" % (new, name), discard=True); idle()
        check(label + ": reopened, nothing missing", nothing_missing(), missing())

    # 1. Moved to another folder, saved straight away (no return to the foreground before).
    d, ids = build("moved")
    before = render("moved-before")
    cmd("object.move", id=ids["in"], start=0.5); cmd("edit.undo"); cmd("edit.redo"); cmd("edit.undo")
    n = R + "/elsewhere/deep/moved"; os.makedirs(os.path.dirname(n)); os.rename(d, n)
    stamp = os.stat(n + "/moved.objekat").st_mtime_ns
    r = cmd("project.save")
    check("moved: the save answers the new path", under(r["path"], n), r)
    check("moved: the file is written there", os.stat(n + "/moved.objekat").st_mtime_ns != stamp)
    idle(); after = render("moved-after")
    check("moved: same sound, reversed, sped up and consolidated included",
          before and after and len(before) == len(after) and max(before) > .01
          and all(abs(a - b) < .003 for a, b in zip(before, after)), (before, after))
    cmd("edit.redo"); check("moved: a redo names the new place", all(under(p, n) for p in paths() if "ext.wav" not in p), paths())
    cmd("edit.undo"); cmd("project.save")
    cmd("consolidate.edit_begin", placement=ids["cons"])
    cmd("consolidate.edit_commit", mode="propagate", force=True); idle()
    check("moved: a consolidated object still opens and renders", not os.path.exists(d) and nothing_missing(), missing())
    cmd("project.save"); moved_ok("moved", d, n, "moved")

    # 2. Renamed, then a return to the foreground; the project is not marked modified for it.
    d, ids = build("renamed"); n = d + " v2"; os.rename(d, n)
    cmd("files.check_changes"); idle()
    check("renamed: followed on the return to the foreground", under(project_path(), n), project_path())
    check("renamed: not marked modified", not cmd("app.info")["dirty"], cmd("app.info"))
    cmd("project.save"); moved_ok("renamed", d, n, "renamed")

    # 3. Renamed with a consolidated object open, and while playing.
    d, ids = build("editing"); n = d + "-x"
    cmd("consolidate.edit_begin", placement=ids["cons"]); os.rename(d, n)
    cmd("project.save"); cmd("consolidate.edit_cancel", discard=True); idle()
    cmd("transport.play", seconds=0.0); time.sleep(.3); os.rename(n, n + "y"); cmd("project.save")
    cmd("transport.stop"); idle(); moved_ok("editing", d, n + "y", "editing")
    check("editing: nor at the middle place", not os.path.exists(n))

    # 4. Another folder has taken the old place: the project is still the one that moved.
    d, ids = build("replaced"); n = d + "-kept"; os.rename(d, n); os.makedirs(d)
    cmd("project.save"); check("replaced: the stranger is left empty", os.listdir(d) == [], os.listdir(d))
    shutil.rmtree(d); moved_ok("replaced", d, n, "replaced")

    # 5. A parked tab's folder moves; its file opened at the new place is the SAME tab.
    d, ids = build("parked"); cmd("object.move", id=ids["in"], start=1.0)
    cmd("tab.new"); idle(); n = d + "-far"; os.rename(d, n)
    count = len(cmd("tab.list")["tabs"])
    first = next(t for t in cmd("tab.list")["tabs"] if t["name"] == "parked")
    cmd("tab.select", id=first["id"]); idle()
    check("parked: back at the new place", under(project_path(), n), project_path())
    check("parked: still modified", cmd("app.info")["dirty"])
    cmd("project.save"); cmd("tab.new"); idle(); m = n + "-again"; os.rename(n, m)
    cmd("tab.open", path=m + "/parked.objekat", discard=True); idle()
    check("parked: opened from its new place, no second tab", len(cmd("tab.list")["tabs"]) == count + 1, cmd("tab.list"))
    moved_ok("parked", d, m, "parked")

    # 6. Deleted, in the Trash: the save is refused, nothing is made, Save As works.
    d, ids = build("deleted"); cmd("object.move", id=ids["in"], start=1.0); shutil.rmtree(d)
    why = refused("project.save")
    check("deleted: the save is refused and says why", why and "cannot be found" in why, why)
    check("deleted: nothing made again", not os.path.exists(d))
    check("deleted: still modified", cmd("app.info")["dirty"])
    refused("consolidate.make", id=ids["ext"]); idle()
    check("deleted: nor by a consolidation", not os.path.exists(d))
    cmd("project.save_as", path=R + "/rescued/rescued.objekat")
    check("deleted: saved elsewhere", os.path.exists(R + "/rescued/rescued.objekat") and not os.path.exists(d))
    d, ids = build("binned"); t = R + "/.Trash/binned"; os.makedirs(R + "/.Trash"); os.rename(d, t)
    check("trashed: the save is refused", refused("project.save"))
    check("trashed: nothing made again", not os.path.exists(d))
    os.rename(t, d); cmd("project.save"); check("put back: saved in place", under(project_path(), d))

    # 7. A new project still makes its folder.
    cmd("project.new", discard=True); cmd("project.save_as", path=R + "/a/b/new.objekat")
    check("new: Save As makes its folder", os.path.exists(R + "/a/b/new.objekat") and os.path.isdir(R + "/a/b/samples"))
    cmd("project.new", discard=True)

shutil.rmtree(R, ignore_errors=True)
print("ALL PASS" if not fails else "FAILED %s" % fails)
sys.exit(1 if fails else 0)
