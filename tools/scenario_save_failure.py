#!/usr/bin/env python3
"""A save that fails is always announced, with its reason (spec M-PRJ-19): folder protected, disk full,
folder gone. The file already on disk stays whole and the project stays modified.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en --socket=/tmp/o.sock
    ./scenario_save_failure.py /tmp/o.sock

On a Mac, makes (and detaches) a small disk image for the full disk; elsewhere that case is skipped, and said.
"""
import os, shutil, subprocess, sys, tempfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient, ObjekatError

R = os.path.realpath(tempfile.mkdtemp(prefix="objekat-savefail-"))
MOUNT = R + "/disk"
fails = []


def check(label, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + label + ("" if ok else "  -> %s" % (detail,)))
    ok or fails.append(label)


def read(path):
    with open(path, "rb") as f: return f.read()


try:
    with ObjekatClient(sys.argv[1], timeout=60) as c:
        def cmd(name, **p): return c.send(name, p or None)
        def said():
            return cmd("app.dialogs", clear=True)["dialogs"]
        def refused(name, **p):
            try: cmd(name, **p); return None
            except ObjekatError as e: return str(e)
        def dirty(): return cmd("app.info")["dirty"]
        def modify(on=[True]): on[0] = not on[0]; cmd("project.set_snap", enabled=on[0])
        def one_with_reason(label, d, name):
            check(label + ": announced once", len(d) == 1, d)
            parts = d[0]["info"].split("\n\n") if d else []
            check(label + ": names the project and gives a reason",
                  len(parts) == 3 and name in parts[0] and len(parts[1]) > 10, d)
            print("      reason: " + (parts[1] if len(parts) == 3 else "?"))

        # 1. A save that works says nothing.
        d = R + "/one"; f = d + "/one.objekat"
        cmd("project.new", discard=True); cmd("project.save_as", path=f); said()
        modify(); r = cmd("debug.save_menu")
        check("works: saved, nothing said", r["saved"] and said() == [] and not dirty())

        # 2. A protected folder: Save, then the API's own answer.
        before = read(f); modify(); os.chmod(d, 0o500)
        try:
            r = cmd("debug.save_menu")
            one_with_reason("protected", said(), "one")
            check("protected: still modified, the file is whole", not r["saved"] and dirty() and read(f) == before)
            why = refused("project.save")
            check("protected: project.save gives the reason", why and f + " (" in why, why)
            check("protected: project.save shows nothing", said() == [])
        finally:
            os.chmod(d, 0o700)
        check("unprotected: the next save works", cmd("debug.save_menu")["saved"] and said() == [])

        # 3. Save As into a protected place.
        ro = R + "/ro"; os.mkdir(ro); os.chmod(ro, 0o500); modify()
        try:
            r = cmd("debug.save_menu", path=ro + "/two")
            one_with_reason("save as", said(), "one")
            check("save as: the project keeps its file", cmd("app.info")["project_path"] == f and dirty())
        finally:
            os.chmod(ro, 0o700)

        # 4. A full disk.
        if sys.platform != "darwin": print("SKIP  full disk: not checked on this system (hdiutil)")
        else:
            img = R + "/full.dmg"
            subprocess.run(["hdiutil", "create", "-size", "4m", "-fs", "HFS+", "-volname", "objfull", img],
                           check=True, capture_output=True)
            os.mkdir(MOUNT)
            subprocess.run(["hdiutil", "attach", img, "-nobrowse", "-mountpoint", MOUNT], check=True, capture_output=True)
            g = MOUNT + "/full/full.objekat"
            cmd("project.save_as", path=g); said()
            before = read(g); modify()
            with open(MOUNT + "/filler", "wb", buffering=0) as w:
                for size in (65536, 512):
                    try:
                        while True: w.write(b"x" * size)
                    except OSError: pass
            r = cmd("debug.save_menu")
            one_with_reason("full disk", said(), "full")
            check("full disk: still modified, the file is whole", not r["saved"] and dirty() and read(g) == before)
            os.remove(MOUNT + "/filler")
            check("full disk: room again, the next save works", cmd("debug.save_menu")["saved"] and said() == [])

        # 5. The folder is gone: its own message, once.
        cmd("project.save_as", path=f); said(); modify(); shutil.rmtree(d)
        cmd("debug.save_menu"); s = said()
        check("gone: announced once, folder named", len(s) == 1 and "can no longer be found" in s[0]["info"], s)
        check("gone: not made again", not os.path.exists(d))
        cmd("project.new", discard=True)
finally:
    if os.path.ismount(MOUNT): subprocess.run(["hdiutil", "detach", MOUNT, "-force"], capture_output=True)
    shutil.rmtree(R, ignore_errors=True)

print("ALL PASS" if not fails else "FAILED %s" % fails)
sys.exit(1 if fails else 0)
