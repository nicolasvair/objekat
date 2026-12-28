#!/usr/bin/env python3
"""One API address per open app (M-APP-13). Headless instances on a throwaway HOME.
Not covered: a windowed app quitting, which deletes its own file (a signal leaves it, the next app sweeps it).

    python3 tools/scenario_api_addresses.py <objekat binary>
"""
import os, shutil, signal, subprocess, sys, tempfile, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import objekat_cli as cli

BIN = sys.argv[1]
HOME = tempfile.mkdtemp(prefix="obja", dir="/tmp")  # short: a socket path holds 103 bytes
FOLDER = os.path.join(HOME, "Library/Application Support/Objekat")
USUAL = os.path.join(FOLDER, "objekat.sock")
ENV = dict(os.environ, HOME=HOME, CFFIXED_USER_HOME=HOME)
procs, results = [], []


def check(name, ok, info=""):
    results.append(ok)
    print("  %s %s %s" % ("OK  " if ok else "FAIL", name, "" if ok else info))


def launch(*more):
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-audio", "--no-recent", *more],
                         env=ENV, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    procs.append(p)
    return p


def pid_path(p):
    return os.path.join(FOLDER, "objekat-%d.sock" % p.pid)


def info(path, seconds=90):
    end = time.time() + seconds
    while True:
        try:
            with cli.ObjekatClient(path, timeout=20) as c:
                return c.send("app.info")
        except OSError:
            if time.time() > end:
                return None
            time.sleep(0.2)


def stop(p, sig=signal.SIGTERM):
    p.send_signal(sig)
    p.wait(20)


try:
    a = launch()
    check("the first app has the usual address", (info(USUAL) or {}).get("api_socket", "").endswith("/objekat.sock"))
    inode = os.stat(USUAL).st_ino
    b, c = launch(), launch()
    check("the second has its own", (info(pid_path(b)) or {}).get("api_socket", "").endswith("-%d.sock" % b.pid))
    check("the third too", info(pid_path(c)) is not None)
    check("the first one's file is untouched", os.stat(USUAL).st_ino == inode)

    project = os.path.join(HOME, "One.objekat")
    with cli.ObjekatClient(pid_path(b)) as k:
        k.send("project.save_as", {"path": project})
    apps = cli.open_apps(FOLDER)
    check("the list shows three apps, the usual address first",
          len(apps) == 3 and apps[0]["socket"] == USUAL, str(apps))
    check("the list says which project is open",
          [x["socket"] for x in apps if "One" in str(x.get("project_name"))] == [pid_path(b)], str(apps))

    d = launch("--socket=" + USUAL)
    check("an explicit address in use is refused", d.wait(60) != 0 and os.stat(USUAL).st_ino == inode)

    stop(b)
    check("stopping the second leaves the first", info(USUAL, 2) is not None)
    stop(a)
    check("stopping the first leaves the third", info(pid_path(c), 2) is not None)
    e = launch()
    check("the usual address, free again, goes to the next app", info(USUAL) is not None)

    stop(c, signal.SIGKILL)
    stop(e, signal.SIGKILL)
    check("a crash leaves both files", os.path.exists(USUAL) and os.path.exists(pid_path(c)))
    f = launch()
    check("the next app takes the usual address over", info(USUAL) is not None)
    check("and sweeps the dead file", not os.path.exists(pid_path(c)))
finally:
    for p in procs:
        if p.poll() is None:
            p.kill()
    shutil.rmtree(HOME, ignore_errors=True)
print("%d/%d" % (sum(results), len(results)))
sys.exit(0 if results and all(results) else 1)
