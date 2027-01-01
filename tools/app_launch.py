#!/usr/bin/env python3
"""What a scenario needs to know about the system it runs on: where to put its files, where the app's folder is, how to launch the app
and stop it. Works for the Swift app (a .app) and for the Rust one (a .app, or a bare executable).
"""
import os, signal, subprocess, sys, tempfile

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ADDRESS_EXT, app_folder  # noqa: F401  (app_folder: for the scenarios)


def executable(app):
    """The program to launch, from a .app or from the program itself."""
    app = os.path.abspath(app)
    return app + "/Contents/MacOS/objekat" if os.path.isdir(app) else app


def temp_root():
    """SHORT: a socket path holds 103 bytes, and the Mac's own temporary folder already takes half of it."""
    return tempfile.gettempdir() if os.name == "nt" else "/tmp"


def temp_dir(prefix="obj"):
    return tempfile.mkdtemp(prefix=prefix, dir=temp_root())


def home_env(home):
    """The environment of an app that believes `home` is the user's folder."""
    env = dict(os.environ, HOME=home, CFFIXED_USER_HOME=home, LOCALAPPDATA=home)
    env.pop("XDG_DATA_HOME", None)
    return env


def address(folder, pid=None):
    """The API address in an app's folder: the usual one, or the one of the process `pid`."""
    return os.path.join(folder, "objekat%s%s" % ("" if pid is None else "-%d" % pid, ADDRESS_EXT))


def launch(app, *args, env=None, log=subprocess.DEVNULL):
    """No window, and nothing in "Recent projects"."""
    return subprocess.Popen([executable(app), "--headless", "--api", "--no-recent", *args], env=env, stdout=log, stderr=log)


def stop(proc, kill=False):
    """Asks (SIGTERM; Windows has nothing to ask with, and cuts), or `kill`: like a crash."""
    if proc.poll() is None:
        proc.kill() if kill or os.name == "nt" else proc.send_signal(signal.SIGTERM)
    return proc.wait(20)
