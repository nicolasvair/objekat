#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""LOCKED editor windows (session format 52): what the document keeps, and what Esc decides.

Headless opens no window: the places are given by hand (`plugin.editor_lock`), and `open` is what the file
would reopen. The geometry itself is `tools/test_editor_window_lock.swift`.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_editor_locks.py /tmp/o.sock
"""

import json, os, shutil, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

SOCK = sys.argv[1]
BIP = os.path.join(HERE, "fixtures", "bip.wav")
WORK = tempfile.mkdtemp(prefix="objk-locks-")
ok, ko = 0, 0


def check(label, cond, detail=""):
    global ok, ko
    if cond:
        ok += 1
        print(f"  OK  {label}")
    else:
        ko += 1
        print(f"  KO  {label}  {detail}")


c = ObjekatClient(SOCK).__enter__()


def locks():
    return {l["editor"]: l for l in c.send("plugin.editor_locks", {})["locks"]}


def plugin(host):
    return c.send("debug.add_test_plugin", {"host": host, "type": "gainTester"})["plugin"]


def doc(path):
    with open(path) as f:
        return json.load(f)


c.send("project.new", {})
obj = c.send("object.add", {"path": BIP, "lane": 0, "start": 0.0})["id"]
main = c.send("stem.list", {})["stems"][0]["id"]
limiter, comp, free = plugin(main), plugin(main), plugin(obj)

path = os.path.join(WORK, "a.objekat")
c.send("project.save_as", {"path": path})
check("no lock: no key in the file", "editorLocks" not in doc(path))
check("format 53", doc(path)["version"] == 53, doc(path)["version"])

# Locking.
c.send("plugin.editor_lock", {"editor": limiter, "locked": True, "x": 2900.5, "y": 900})
c.send("plugin.editor_lock", {"editor": comp, "locked": True, "x": -300, "y": 700, "open": False})
l = locks()
check("two locks, on the Main", set(l) == {limiter, comp} and all(v["host"] == main and v["kind"] == "plugin" for v in l.values()), l)
try:
    c.send("plugin.editor_lock", {"editor": main, "locked": True, "x": 0, "y": 0})
    check("a host is not an editor", False)
except ObjekatError as e:
    check("a host is not an editor", "unknown editor" in str(e), e)
try:
    c.send("plugin.editor_lock", {"editor": free, "locked": True})
    check("no window, no place: refused", False)
except ObjekatError as e:
    check("no window, no place: refused", "needed" in str(e), e)

# Esc.
c.send("selection.set", {"ids": [obj]})
r = c.send("debug.escape", {"open_editors": [limiter, free]})
check("Esc, one unlocked open: closes, selection kept", r["closed_editors"] and c.send("selection.get", {})["ids"] == [obj], r)
r = c.send("debug.escape", {"open_editors": [limiter, comp]})
check("Esc, only locked ones open: nothing closed, deselected",
      not r["closed_editors"] and not c.send("selection.get", {})["ids"], r)

# The file.
c.send("project.save", {})
f = doc(path)["editorLocks"]
check("written: places and open", f == {limiter: {"x": 2900.5, "y": 900, "open": True}, comp: {"x": -300, "y": 700, "open": False}}, f)
c.send("project.new", {})
check("a new project has none", not locks())
c.send("project.open", {"path": path})
l = locks()
check("read back, the off-screen place kept", l[limiter]["x"] == 2900.5 and l[limiter]["open"] and not l[comp]["open"], l)
c.send("project.save", {})
check("saved again without a window: unchanged", doc(path)["editorLocks"] == f, doc(path).get("editorLocks"))

# A copy is not locked; a deleted plugin leaves the file, and an undo gives it back.
c.send("plugin.copy", {"from": main, "plugin": limiter, "to": obj})
check("a copy is not locked", set(locks()) == {limiter, comp}, locks())
c.send("plugin.remove", {"host": main, "plugin": comp})
c.send("project.save", {})
check("a deleted plugin's lock is not saved", set(doc(path)["editorLocks"]) == {limiter}, doc(path)["editorLocks"])
c.send("edit.undo", {})
c.send("project.save", {})
check("deletion undone: its lock is back", set(doc(path)["editorLocks"]) == {limiter, comp}, doc(path)["editorLocks"])

# Tabs.
first = next(t for t in c.send("tab.list", {})["tabs"] if t["active"])
c.send("tab.new", {})
check("another tab: no lock", not locks())
c.send("tab.select", {"id": first["id"]})
check("back on the tab: locks and open state", locks()[limiter]["open"] and not locks()[comp]["open"], locks())

# Unlocking.
for e in (limiter, comp):
    c.send("plugin.editor_lock", {"editor": e, "locked": False})
check("unlocked", not locks())
c.send("project.save", {})
check("no lock left: no key", "editorLocks" not in doc(path))

# An image effect goes under its own id.
from video_scenario_common import make_fixtures  # noqa
movie = os.path.join(make_fixtures(os.path.join(WORK, "fx")), "aac_mov.mov")
grp = c.send("video.import", {"path": movie, "lane": 3, "start": 0.0})["id"]
fx = c.send("video.effect.add", {"id": grp, "kind": "blur"})
fx = fx["effect"]
c.send("plugin.editor_lock", {"editor": fx, "locked": True, "x": 10, "y": 500})
c.send("project.save", {})
check("an image effect's window locks too", locks()[fx]["kind"] == "image" and fx in doc(path).get("editorLocks", {}), locks())

shutil.rmtree(WORK, ignore_errors=True)
print(f"\n{ok} OK, {ko} FAILED")
sys.exit(1 if ko else 0)
