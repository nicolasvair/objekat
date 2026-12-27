#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Extensions that stay (M-CTL-15, M-CTL-16): a tool in the bar with its key, a permanent panel, and a project that opens and
loses nothing when the extension is not there.

The two example extensions of `tools/` are copied into a folder of the test's own (OBJEKAT_EXTENSIONS_DIR), beside some that
misbehave on purpose: killed in the middle of their work, hung and deaf to SIGTERM, answering nonsense. Whatever they do, the app
answers, the project is what it was or one undo step away, and what each keeps is compared as JSON.

    ./scenario_extensions_stay.py /path/to/objekat.app [tool|keys|panel|absent|killed|hung|nonsense|limits|undo|tabs|anyhow]
                                                                                    (ENGINE=rust for the other engine)

Exit: 0 if every assertion passes.
"""
import atexit, json, os, random, shutil, subprocess, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

APP, WANT = sys.argv[1], sys.argv[2:]
BIN = os.path.join(APP, "Contents", "MacOS", "objekat")
WORK = tempfile.mkdtemp(prefix="objext-")
ko, serial = 0, 0
N, B, C, G = 45, 11, 8, 5                 # physical keys that type the same letter on QWERTY and AZERTY
NUMBER, CHECK = "example-tool-extension", "example-panel-extension"


def check(label, cond, detail=""):
    global ko
    print("%s %s%s" % ("ok   " if cond else "FAIL ", label, "" if cond else "   " + str(detail)[:900]), flush=True)
    ko += not cond
    return cond


def same(label, x, y): return check(label, x == y, "%s / %s" % (json.dumps(x, sort_keys=True)[:400], json.dumps(y, sort_keys=True)[:400]))


def app(folder, *args):
    """An app whose extensions are the ones of `folder`. Answers its calls and its process."""
    global serial
    serial += 1
    sock = "/tmp/obje%d-%d.sock" % (os.getpid(), serial)
    p = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--socket=" + sock,
                          "--virtual-audio=bs:256"] + (["--engine=rust"] if os.environ.get("ENGINE") == "rust" else []) + list(args),
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                         env=dict(os.environ, OBJ_SKIP_REAL_CARD="1", OBJEKAT_EXTENSIONS_DIR=folder))
    atexit.register(lambda: (p.kill(), os.path.exists(sock) and os.remove(sock)))
    for _ in range(240):
        if os.path.exists(sock):
            break
        time.sleep(0.25)
    c = ObjekatClient(sock)
    c.connect()

    def a(m, **k): return c.send(m, k or None)
    a.process, a.socket = p, sock
    return a


def quit_app(a):
    a.process.terminate()
    a.process.wait(20)


def refused(label, code, a, m, **k):
    try:
        r = a(m, **k)
        return check(label, False, "accepted: %s" % r)
    except ObjekatError as e:
        return check(label, code in str(getattr(e, "code", "")) + str(e), e)


def wait(f, t=8.0):
    end = time.time() + t
    while True:
        r = f()
        if r or time.time() > end:
            return r
        time.sleep(0.03)


def folder(name, *examples):
    d = os.path.join(WORK, name)
    os.makedirs(d)
    for e in examples:
        shutil.copytree(os.path.join(HERE, e), os.path.join(d, e))
    return d


CLIENT = open(os.path.join(HERE, NUMBER, "number.py")).read()
CLIENT = "#!/usr/bin/env python3\nimport json, os, signal, socket, sys, time\n" + CLIENT[CLIENT.index("class Objekat"):CLIENT.index("def main")] + """
app = Objekat(os.environ["OBJEKAT_SOCKET"]); token = os.environ["OBJEKAT_EXTENSION_TOKEN"]
ids = [i for i in os.environ.get("OBJEKAT_OBJECT_IDS", "").split(",") if i]
"""


def extension(where, name, code, **manifest):
    d = os.path.join(where, name)
    os.makedirs(d)
    with open(os.path.join(d, "x.py"), "w") as f:
        f.write(CLIENT + code)
    os.chmod(os.path.join(d, "x.py"), 0o755)
    with open(os.path.join(d, "manifest.json"), "w") as f:
        json.dump(dict({"name": name.capitalize(), "executable": "x.py"}, **manifest), f)


def tone():
    f = os.path.join(WORK, "t.wav")
    if not os.path.exists(f):
        with wave.open(f, "wb") as w:
            w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000); w.writeframes(b"\x10\x20" * 48000)
    return f


# ---- reading ----------------------------------------------------------------------------------------------------------------
def make(a, names="abc"):
    return [a("object.add", path=tone(), lane=k, start=2 * k, name=n)["id"] for k, n in enumerate(names)]


def pick(a, ids):
    for k, i in enumerate(ids): a("selection.click", id=i, cmd=k > 0)


def names(a, ids): return [a("object.get", id=i)["name"] for i in ids]
def tool(a, f): return next((t for t in a("extension.project")["tools"] if t["script"] == f), None)
def panel(a, f): return next((t for t in a("extension.project")["panels"] if t["script"] == f), None)
def stored(a, f): return a("extension.project")["stored"].get(f)
def dialogs(a): return json.dumps(a("app.dialogs", clear=True)["dialogs"])


def click(a, f, **k):
    a("extension.tool.click", **k)
    return check("the click is worked on to its end", wait(lambda: not tool(a, f)["running"]), "still running")


def live(a, f): return wait(lambda: (panel(a, f) or {}).get("panel_id"))


def content(a):
    """The project as it stands: objects, stems, what the extensions keep."""
    s = a("project.get_state")
    return {k: s.get(k) for k in ("items", "stems", "extensions", "tempo", "comments")}


def on_disk(path):
    with open(path) as f:
        return json.load(f)


def tick(a, f, **values): a("extension.panel.input", panel_id=panel(a, f)["panel_id"], values=values)
def data(a, f): return (stored(a, f) or {}).get("data", {})
def ticked(a, f): return a("extension.panel.get", panel_id=panel(a, f)["panel_id"])["values"]


# ---- sections ---------------------------------------------------------------------------------------------------------------
def section_tool():
    a = app(folder("tool", NUMBER))
    ids = make(a)
    t = tool(a, NUMBER)
    check("the tool is in the bar, with its key", t and t["title"] == "Number" and t["key"] == "n" and not t["reason"] and not t["key_reason"], t)
    e = a("extension.list")["scripts"][0]
    check("listed, with no entry of its own in the menu", e["tool"] == {"title": "Number", "key": "n"} and e["panel"] is None and e["entries"] == [], e)
    refused("no click with another tool in hand", "invalid_state", a, "extension.tool.click", id=ids[0])
    # Held, then locked.
    r = a("mapping.key", key_code=N)
    check("its key takes it in hand", r["outcome"] == "extension_tool" and r["consumed"], r)
    check("... for the hold", {k: a("tool.get")[k] for k in ("tool", "locked", "held_by_key")}
          == {"tool": "extension:" + NUMBER, "locked": False, "held_by_key": True}, a("tool.get"))
    check("an auto-repeat is swallowed", a("mapping.key", key_code=N, repeat=True)["consumed"])
    a("mapping.key", key_code=N, down=False)
    check("let go: the selection tool", a("tool.get")["tool"] == "selection", a("tool.get"))
    a("mapping.key", key_code=N, modifiers=["shift"])
    a("mapping.key", key_code=N, modifiers=["shift"], down=False)
    check("with shift: locked", a("tool.get")["tool"] == "extension:" + NUMBER and a("tool.get")["locked"], a("tool.get"))
    check("with cmd, alt or ctrl: not its key", all(a("mapping.key", key_code=N, modifiers=[m])["outcome"] != "extension_tool" for m in ("cmd", "alt", "ctrl")))
    # Used.
    start = content(a)
    click(a, NUMBER, id=ids[1])
    same("one click: numbered", names(a, ids), ["a", "01 b", "c"])
    click(a, NUMBER, id=ids[0], time=0.5, lane=0)
    same("the next: the count goes on", names(a, ids), ["02 a", "01 b", "c"])
    same("the count is in the project", data(a, NUMBER), {"next": 3})
    click(a, NUMBER)
    same("a click in the void changes nothing", names(a, ids), ["02 a", "01 b", "c"])
    done = content(a)
    a("edit.undo")
    same("one undo takes back a whole click", [names(a, ids), data(a, NUMBER)], [["a", "01 b", "c"], {"next": 2}])
    a("edit.undo")
    same("the second undo: the project before", content(a), start)
    a("edit.redo"); a("edit.redo")
    same("redone: the same project", content(a), done)
    pick(a, ids)
    click(a, NUMBER, id=ids[2])
    same("a click on the selection: all of it, in the order it plays", names(a, ids), ["03 a", "04 b", "05 c"])
    a("tool.set", tool="extension:" + NUMBER)
    a("debug.escape")
    check("Esc gives the selection tool back", a("tool.get")["tool"] == "selection" and a("tool.get")["locked"], a("tool.get"))
    same("nothing was said", dialogs(a), "[]")


def section_keys():
    d = folder("keys", NUMBER)
    for name, key in (("aaa", "n"), ("zzz", "n"), ("cutter", "c"), ("menu", "m"), ("wide", "nn"), ("digit", "4"), ("mute", None), ("gee", "G")):
        extension(d, name, "", tool=dict({"title": name.capitalize()}, **({"key": key} if key else {})))
    a = app(d)
    ids = make(a)
    t = {x["script"]: x for x in a("extension.project")["tools"]}
    same("every tool has its button", sorted(t), sorted([NUMBER, "aaa", "zzz", "cutter", "menu", "wide", "digit", "mute", "gee"]))
    same("one key asked for by three: the first by folder name has it", [t["aaa"]["key"], t[NUMBER]["key"], t["zzz"]["key"]], ["n", None, None])
    check("... the others say who", all("“Aaa”" in (t[k]["key_reason"] or "") for k in (NUMBER, "zzz")), t)
    check("Objekat's keys are not for sale, and it says so", all(t[k]["key"] is None and t[k]["key_reason"] for k in ("cutter", "menu")), t)
    check("not one letter: refused, and said", all(t[k]["key"] is None and t[k]["key_reason"] for k in ("wide", "digit")), t)
    check("no key asked for: nothing to say", t["mute"]["key"] is None and t["mute"]["key_reason"] is None, t["mute"])
    check("a capital is the letter", t["gee"]["key"] == "g", t["gee"])
    check("every one can be taken in hand all the same", all(x["reason"] is None for x in t.values()), t)
    a("tool.set", tool="extension:zzz")
    check("... by its button", a("tool.get")["tool"] == "extension:zzz")
    a("tool.set", tool="selection")
    a("mapping.key", key_code=N)
    check("the key takes the first", a("tool.get")["tool"] == "extension:aaa", a("tool.get"))
    a("mapping.key", key_code=N, down=False)
    r = a("mapping.key", key_code=C)
    check("C is Cut's: the app's, not the extension's", r["outcome"] == "app" and a("tool.get")["tool"] == "selection", r)
    # A mapping of the user's on that key wins, and it is said.
    m = a("mapping.add", source={"type": "key", "keyCode": N}, target={"type": "action", "action": "transport.playStop"})["mapping"]["id"]
    r = a("mapping.key", key_code=N)
    check("a mapping of the user's wins the key", r["outcome"] == "user" and a("tool.get")["tool"] == "selection", r)
    a("mapping.key", key_code=N, down=False)
    x = tool(a, "aaa")
    check("... and the button says so", x["key"] is None and x["key_reason"], x)
    a("mapping.remove", id=m)
    check("the mapping gone, the key is its own again", tool(a, "aaa")["key"] == "n")
    # The first goes: the next takes the key, once the folder is read again.
    a("tool.set", tool="extension:aaa")
    shutil.rmtree(os.path.join(d, "aaa"))
    a("extension.reload")
    check("the tool in hand is gone: the selection tool", a("tool.get")["tool"] == "selection", a("tool.get"))
    check("the key goes to the next", tool(a, NUMBER)["key"] == "n" and tool(a, "zzz")["key"] is None, a("extension.project")["tools"])
    check("a tool the project never used leaves nothing behind", tool(a, "aaa") is None and a("extension.project")["absent"] == [])


def section_panel():
    d = folder("panel", CHECK)
    a = app(d)
    make(a)
    path = os.path.join(WORK, "p1", "p.objekat")
    a("project.save_as", path=path)
    check("saved, nothing of any extension in the file", "extensions" not in on_disk(path) and not a("app.info")["dirty"])
    a("extension.panel.show", script=CHECK)
    check("open: its script has declared it", live(a, CHECK), panel(a, CHECK))
    check("the project is modified: the panel is part of it", a("app.info")["dirty"])
    same("nothing ticked", ticked(a, CHECK), {"levels": False, "fades": False, "names": False, "stage": "edit"})
    pid = panel(a, CHECK)["panel_id"]
    for press in ("validate", "cancel"):
        refused("nothing to %s" % press, "invalid_state", a, "extension.panel.input", panel_id=pid, press=press)
    before = content(a)
    tick(a, CHECK, levels=True)
    check("ticked: kept in the project", wait(lambda: data(a, CHECK).get("levels") is True), stored(a, CHECK))
    tick(a, CHECK, stage="mix")
    check("... and the next", wait(lambda: data(a, CHECK).get("stage") == "mix"), stored(a, CHECK))
    # At work beside it.
    ids = [o["id"] for o in a("project.get_state")["items"]]
    a("object.rename", id=ids[0], name="at work")
    check("still there while one works", panel(a, CHECK)["panel_id"] == pid)
    a("edit.undo"); a("edit.undo")
    check("undone: the panel follows", wait(lambda: ticked(a, CHECK)["stage"] == "edit" and ticked(a, CHECK)["levels"]), ticked(a, CHECK))
    a("edit.undo")
    check("undone again", wait(lambda: not ticked(a, CHECK)["levels"]), ticked(a, CHECK))
    same("the project of before the first tick", {k: v for k, v in content(a).items()}, before)
    a("edit.redo"); a("edit.redo")
    check("redone: it follows too", wait(lambda: ticked(a, CHECK)["stage"] == "mix" and ticked(a, CHECK)["levels"]), ticked(a, CHECK))
    a("debug.escape")
    check("Esc leaves it open", panel(a, CHECK)["panel_id"] == pid)
    a("project.save")
    kept = on_disk(path)["extensions"]
    same("the file: its name, its panel, its data", kept, {CHECK: {
        "name": "Session checklist", "panel": {"title": "Checklist", "open": True},
        "data": {"levels": True, "fades": False, "names": False, "stage": "mix"}}})
    # The app closed and opened again.
    quit_app(a)
    a = app(d)
    check("a new app: no panel of its own", a("extension.project")["panels"] == [])
    a("project.open", path=path)
    check("the project opens it again", live(a, CHECK), panel(a, CHECK))
    check("... as it was", wait(lambda: ticked(a, CHECK) == kept[CHECK]["data"]), ticked(a, CHECK))
    check("opening does not modify the project", not a("app.info")["dirty"])
    a("extension.panel.show", script=CHECK, shown=False)
    check("closed", panel(a, CHECK) is None and a("app.info")["dirty"], panel(a, CHECK))
    a("project.save")
    a("project.new")
    check("a new project has none", a("extension.project")["panels"] == [] and a("extension.project")["stored"] == {})
    a("project.open", path=path)
    time.sleep(1)
    same("left closed: it stays closed, and keeps its data", [a("extension.project")["panels"], data(a, CHECK)], [[], kept[CHECK]["data"]])


ODD = {"never seen": {"name": "Never seen", "version": 9, "tool": {"title": "Weird", "key": "b", "more": [1, 2.5, None]},
                      "panel": {"title": "Odd panel", "open": True, "side": "left"}, "future": {"deep": [{"er": "é \u2028 \\"}]},
                      "data": {"x": [1, -2, 0.1, 1e-9, 9007199254740991, True, None, "", {"": {}}], "y": {"z": []}}},
       "no data": {"name": "No data", "panel": {"title": "P", "open": False}}, "a string": "what is this", "a number": 12,
       "data is not an object": {"data": [1, 2]}, "../../../bin/sh": {"panel": {"open": True}}}


def section_absent():
    d = folder("absent", NUMBER, CHECK)
    away = folder("away")
    a = app(d)
    ids = make(a)
    path = os.path.join(WORK, "p2", "p.objekat")
    a("tool.set", tool="extension:" + NUMBER)
    click(a, NUMBER, id=ids[0]); click(a, NUMBER, id=ids[2])
    a("extension.panel.show", script=CHECK)
    live(a, CHECK)
    tick(a, CHECK, names=True, stage="done")
    wait(lambda: data(a, CHECK).get("stage") == "done")
    a("project.save_as", path=path)
    kept = on_disk(path)
    check("the file holds both", set(kept["extensions"]) == {NUMBER, CHECK}, kept.get("extensions"))
    check("the format is the one of before", kept["version"] == 57, kept["version"])
    quit_app(a)

    # Without them.
    for n in (NUMBER, CHECK):
        shutil.move(os.path.join(d, n), os.path.join(away, n))
    a = app(d)
    a("project.open", path=path)
    check("opens without them", len(a("project.get_state")["items"]) == 3)
    check("both said to be absent", a("extension.project")["absent"] == sorted([NUMBER, CHECK]), a("extension.project")["absent"])
    t = tool(a, NUMBER)
    check("the tool is there, greyed, with its name", t and t["title"] == "Number" and "Number the objects" in (t["reason"] or ""), t)
    refused("it cannot be taken in hand", "invalid_state", a, "tool.set", tool="extension:" + NUMBER)
    check("nor by the key it had", a("mapping.key", key_code=N)["outcome"] == "passed")
    p = wait(lambda: panel(a, CHECK))
    check("the panel is there, greyed, with its name", p and p["state"] == "absent" and "Session checklist" in p["reason"] and not p["panel_id"], p)
    check("opening does not modify the project", not a("app.info")["dirty"])
    same("nothing was asked", dialogs(a), "[]")
    a("object.rename", id=ids[1], name="touched")
    a("project.save")
    same("saved without them: the same JSON", on_disk(path)["extensions"], kept["extensions"])
    a("project.open", path=path); a("project.save")
    copy = os.path.join(WORK, "p2 copy", "copy.objekat")
    a("project.save_copy", path=copy)
    copy = next(os.path.join(copy, f) for f in os.listdir(copy) if f.endswith(".objekat") or f.endswith(".json"))
    same("twice, and in a copy", [on_disk(path)["extensions"], on_disk(copy)["extensions"]], [kept["extensions"]] * 2)

    # Back, first in the app that is running, then in a new one.
    for n in (NUMBER, CHECK):
        shutil.move(os.path.join(away, n), os.path.join(d, n))
    a("extension.reload")
    check("back: the panel is live again", live(a, CHECK), panel(a, CHECK))
    same("... with what it had", ticked(a, CHECK), kept["extensions"][CHECK]["data"])
    a("tool.set", tool="extension:" + NUMBER)
    click(a, NUMBER, id=ids[1])
    same("the tool counts on from where it was", names(a, ids), ["01 a", "03 touched", "02 c"])
    # Its panel closed while it is away: nothing else goes.
    a("project.save")
    kept = on_disk(path)["extensions"]
    quit_app(a)
    shutil.rmtree(os.path.join(d, CHECK))
    a = app(d)
    a("project.open", path=path)
    wait(lambda: panel(a, CHECK))
    a("extension.panel.show", script=CHECK, shown=False)
    check("the greyed panel can be closed", panel(a, CHECK) is None)
    a("project.save")
    kept[CHECK]["panel"]["open"] = False
    same("... and only that changes", on_disk(path)["extensions"], kept)

    # Whatever the file says.
    doc = on_disk(path)
    doc["extensions"] = dict(ODD)
    with open(path, "w") as f:
        json.dump(doc, f)
    a("project.open", path=path)
    check("a file full of the unknown opens", len(a("project.get_state")["items"]) == 3)
    time.sleep(0.5)
    a("object.rename", id=ids[1], name="again")
    a("project.save")
    same("... and is written back as it was", on_disk(path)["extensions"], ODD)
    check("a folder's name is looked up, never followed", panel(a, "../../../bin/sh")["state"] == "absent", panel(a, "../../../bin/sh"))
    for junk in ("text", [1], 3, None):
        doc["extensions"] = junk
        with open(path, "w") as f:
            json.dump(doc, f)
        a("project.open", path=path)
        check("`extensions` = %r: the project opens" % (junk,), len(a("project.get_state")["items"]) == 3 and a("extension.project")["stored"] == {})


def section_killed():
    d = folder("killed", NUMBER, CHECK)
    extension(d, "half", """
app.send("batch", {"commands": [{"cmd": "object.rename", "params": {"id": i, "name": "half"}} for i in ids[:1]]
                             + [{"cmd": "extension.data.set", "params": {"token": token, "values": {"done": 1}}}]})
os.kill(os.getpid(), signal.SIGKILL)
""", tool={"title": "Half"})
    extension(d, "cut-off", """
b = json.dumps({"id": 1, "cmd": "batch", "params": {"commands": [{"cmd": "object.rename", "params": {"id": i, "name": "x"}} for i in ids]}}).encode()
app.sock.sendall(b[:len(b) // 2]); os.kill(os.getpid(), signal.SIGKILL)
""", tool={"title": "Cut off"})
    extension(d, "unread", """
for k in range(40): app.sock.sendall(json.dumps({"id": k, "cmd": "extension.data.set", "params": {"token": token, "values": {"k": k}}}).encode() + b"\\n")
os.kill(os.getpid(), signal.SIGKILL)
""", tool={"title": "Unread"})
    extension(d, "refusing", 'sys.stderr.write("no such thing\\n"); sys.exit(3)', tool={"title": "Refusing"})
    a = app(d)
    ids = make(a)
    start = content(a)
    pick(a, ids)
    a("tool.set", tool="extension:half")
    click(a, "half", id=ids[0])
    same("killed after its first batch: that batch is whole", [names(a, ids), data(a, "half")], [["half", "b", "c"], {"done": 1}])
    check("... it is reported", "Half" in dialogs(a))
    end = content(a)
    a("edit.undo")
    same("... and one undo takes it back", content(a), start)
    a("edit.redo")
    same("... one redo gives it again", content(a), end)
    a("edit.undo")
    a("tool.set", tool="extension:cut-off")
    click(a, "cut-off", id=ids[0])
    same("killed in the middle of a sentence: nothing changed", content(a), start)
    a("tool.set", tool="extension:refusing")
    dialogs(a)
    click(a, "refusing", id=ids[0])
    check("one that refuses is heard", "no such thing" in dialogs(a))
    a("tool.set", tool="extension:unread")
    click(a, "unread", id=ids[0])
    time.sleep(0.5)
    k = data(a, "unread").get("k", -1)
    n = 0
    while content(a) != start and n < 300:
        a("edit.undo"); n += 1
    check("killed with writes on the way: every one undone (%d kept)" % (k + 1), content(a) == start, n)
    # The panel.
    a("extension.panel.show", script=CHECK)
    live(a, CHECK)
    tick(a, CHECK, fades=True)
    wait(lambda: data(a, CHECK).get("fades"))
    kept = stored(a, CHECK)
    subprocess.run(["pkill", "-9", "-f", os.path.join(d, CHECK)])
    p = wait(lambda: panel(a, CHECK)["state"] == "stopped" and panel(a, CHECK))
    check("the panel's process killed: greyed, it says why", p and p["reason"] and not p["panel_id"], p)
    same("its data is intact", stored(a, CHECK), kept)
    time.sleep(1)
    check("not launched again by itself", panel(a, CHECK)["state"] == "stopped")
    a("extension.panel.show", script=CHECK, shown=False); a("extension.panel.show", script=CHECK)
    check("closed and opened: live again, as it was", live(a, CHECK) and ticked(a, CHECK)["fades"], panel(a, CHECK))
    a("object.rename", id=ids[0], name="alive")
    check("the app works on", names(a, ids)[0] == "alive")


def section_hung():
    d = folder("hung", NUMBER)
    deaf = 'signal.signal(signal.SIGTERM, signal.SIG_IGN); open(os.environ["OBJEKAT_EXTENSION_DIR"] + "/pid", "w").write(str(os.getpid()))\n'
    extension(d, "deaf", deaf + "while True: time.sleep(1)", tool={"title": "Deaf"})
    extension(d, "spin", deaf + "while True: pass", panel={"title": "Spin"})
    extension(d, "late", 'signal.signal(signal.SIGTERM, signal.SIG_IGN)\nopen(os.environ["OBJEKAT_EXTENSION_DIR"] + "/up", "w").close()\n'
              'time.sleep(1.2)\ntry: app.send("extension.data.set", {"token": token, "values": {"late": 1}}); r = "accepted"\n'
              'except RuntimeError as e: r = str(e)\nopen(os.environ["OBJEKAT_EXTENSION_DIR"] + "/said", "w").write(r)', tool={"title": "Late"})
    a = app(d)
    ids = make(a)
    start = content(a)

    def pid(n):
        f = os.path.join(d, n, "pid")
        return wait(lambda: os.path.exists(f) and open(f).read().isdigit() and int(open(f).read()))

    def dead(p):
        try:
            os.kill(p, 0)
            return False
        except ProcessLookupError:
            return True
    a("tool.set", tool="extension:deaf")
    a("extension.tool.click", id=ids[0])
    p = pid("deaf")
    check("hung: it runs, the app answers", tool(a, "deaf")["running"] and a("app.info"))
    refused("a second click is refused", "Esc stops it", a, "extension.tool.click", id=ids[0])
    a("object.rename", id=ids[0], name="meanwhile"); a("edit.undo")
    a("transport.play"); time.sleep(0.3)
    check("one works and plays on", a("transport.state")["playing"], a("transport.state"))
    a("transport.stop")
    a("tool.set", tool="extension:" + NUMBER)
    click(a, NUMBER, id=ids[1])
    same("another tool works beside it", names(a, ids)[1], "01 b"); a("edit.undo")
    t = time.time()
    a("debug.escape")
    check("Esc: at once, the selection tool, and it is stopped", time.time() - t < 0.5 and a("tool.get")["tool"] == "selection" and not tool(a, "deaf")["running"])
    check("... deaf to it, it is made to within 2 s and some", wait(lambda: dead(p), 4))
    same("... without a word", dialogs(a), "[]")
    same("the project has not moved", content(a), start)
    # A late write, once stopped.
    a("tool.set", tool="extension:late")
    a("extension.tool.click", id=ids[0])
    wait(lambda: os.path.exists(os.path.join(d, "late", "up")))
    a("debug.escape")
    said = wait(lambda: os.path.exists(os.path.join(d, "late", "said")) and open(os.path.join(d, "late", "said")).read())
    check("what it writes after that is refused", said and "invalid_state" in said and data(a, "late") == {}, said)
    # A panel that never declares anything.
    a("extension.panel.show", script="spin")
    q = pid("spin")
    x = panel(a, "spin")
    check("a panel hung before it says anything: open, empty, the app answers", x["state"] == "running" and x["panel_id"] is None, x)
    a("extension.panel.show", script="spin", shown=False)
    check("closed at once", panel(a, "spin") is None)
    check("... and its process with it", wait(lambda: dead(q), 4))
    # The app goes with one hung.
    os.remove(os.path.join(d, "deaf", "pid"))
    a("tool.set", tool="extension:deaf")
    a("extension.tool.click", id=ids[0])
    p = pid("deaf")
    quit_app(a)
    check("the app gone: it does not outlive it", wait(lambda: dead(p), 6))


def section_nonsense():
    d = folder("nonsense", CHECK)
    extension(d, "babble", r"""
for line in (b"\xff\xfe\x00garbage", b"{", b"[]", b"12", b"null", b'{"cmd": 3}', b'{"cmd": "extension.data.set"}', b"{" * 5000,
             b'{"cmd": "extension.data.set", "params": {"token": "' + token.encode() + b'", "values": 1e999}}'):
    app.sock.sendall(line + b"\n")
for bad in ([], "x", {"token": 5}, {"token": token, "values": [1]}, {"token": token}, {"token": "no", "values": {}}):
    app.sock.sendall(json.dumps({"id": 1, "cmd": "extension.data.set", "params": bad}).encode() + b"\n")
app.sock.shutdown(socket.SHUT_WR)
while app.sock.recv(65536): pass
""", tool={"title": "Babble"})
    extension(d, "wrong", r"""
def tried(cmd, p):
    try: app.send(cmd, p); return "accepted"
    except RuntimeError as e: return e.args[0]["code"]
out = [tried("extension.panel.open", dict({"token": token}, **p)) for p in (
    {"controls": 3}, {"controls": [1]}, {"controls": [{"id": "a", "kind": "volcano", "label": "x"}]},
    {"controls": [{"id": "a", "kind": "number", "label": "x"}]}, {"controls": [], "object": ids[0] if ids else token},
    {"controls": [], "remember": True})]
p = app.send("extension.panel.open", {"token": token, "controls": [{"id": "a", "kind": "bool", "label": "x"}]})["panel_id"]
out += [tried("extension.panel.update", {"panel_id": p, "values": {"nope": 1}}), tried("extension.panel.update", {"panel_id": p, "values": {"a": "z"}})]
open(os.environ["OBJEKAT_EXTENSION_DIR"] + "/out", "w").write(json.dumps(out))
""", panel={"title": "Wrong"})
    with open(os.path.join(d, "wrong", "x.py"), "a") as f:
        f.write("time.sleep(60)\n")
    for n, text in (("bad-json", "{"), ("bad-tool", json.dumps({"executable": "x", "tool": "n"})), ("no-title", json.dumps({"executable": "x", "tool": {"key": "n"}}))):
        os.makedirs(os.path.join(d, n))
        with open(os.path.join(d, n, "manifest.json"), "w") as f:
            f.write(text)
    extension(d, "gone", "", tool={"title": "Gone", "key": "b"}, panel={"title": "Gone"})
    os.remove(os.path.join(d, "gone", "x.py"))
    extension(d, "needs", "", tool={"title": "Needs"}, requires=["no.such.command"])
    a = app(d)
    ids = make(a)
    start = content(a)
    check("a manifest that cannot be read costs only its own", {s["name"] for s in a("extension.list")["scripts"]} == {"babble", "wrong", "gone", "needs", CHECK})
    a("tool.set", tool="extension:babble")
    click(a, "babble", id=ids[0])
    same("nonsense on the socket: nothing changed", content(a), start)
    check("... and the app answers", a("app.info"))
    for n in ("gone", "needs"):
        t = tool(a, n)
        check("a program or a command missing: greyed, and why (%s)" % n, t["reason"] and t["key"] is None, t)
        refused("... not to be taken in hand", "invalid_state", a, "tool.set", tool="extension:" + n)
    a("extension.panel.show", script="wrong")
    f = os.path.join(d, "wrong", "out")
    out = wait(lambda: os.path.exists(f) and open(f).read())
    check("controls that make no sense are refused one by one", out and all(c in ("bad_params", "not_found") for c in json.loads(out)), out)
    check("... and the panel holds", panel(a, "wrong")["panel_id"])
    refused("a kind of value it has not", "bad_params", a, "extension.panel.input", panel_id=panel(a, "wrong")["panel_id"], values={"a": "z"})
    a("extension.panel.show", script="gone")
    p = panel(a, "gone")
    check("a panel whose program is missing: greyed, and why", p["state"] == "stopped" and "x.py" in p["reason"], p)
    refused("no panel where there is none", "not_found", a, "extension.panel.show", script="babble")


def section_limits():
    """What an extension may keep, and whose."""
    d = folder("limits", NUMBER, CHECK)
    extension(d, "greedy", r"""
def tried(v, **more):
    try: app.send("extension.data.set", dict({"token": token, "values": v}, **more)); return "accepted"
    except RuntimeError as e: return e.args[0]["code"]
def nest(n):
    v = 1
    for _ in range(n): v = [v]
    return v
out = [tried({"a": "x" * 900000}), tried({"b": "x" * 200000}), tried({"deep": nest(32)}), tried({"deeper": nest(33)}), tried({"deepest": nest(400)}),
       tried({"a": None, "é": "é\u2028\ud83c\udfb5", "n": 0.1, "big": 9007199254740991})]
other = [s["name"] for s in app.send("extension.list")["scripts"]]
out.append(sorted(app.send("extension.data.get", {"token": token})["data"]))
open(os.environ["OBJEKAT_EXTENSION_DIR"] + "/out", "w").write(json.dumps(out) + "\n" + token)
""", tool={"title": "Greedy"})
    a = app(d)
    ids = make(a)
    a("tool.set", tool="extension:greedy")
    click(a, "greedy", id=ids[0])
    out, token = open(os.path.join(d, "greedy", "out")).read().split("\n")
    same("1 MB and 32 levels at most", json.loads(out), ["accepted", "bad_params", "accepted", "bad_params", "bad_params", "accepted", ["big", "deep", "n", "é"]])
    refused("its token is void once it has ended", "invalid_state", a, "extension.data.set", token=token, values={"x": 1})
    refused("... to read too", "invalid_state", a, "extension.data.get", token=token)
    refused("a made-up token is nobody's", "invalid_state", a, "extension.data.get", token=CHECK)
    refused("... nor a panel's", "invalid_state", a, "extension.panel.open", token="x", controls=[])
    path = os.path.join(WORK, "p3", "p.objekat")
    a("project.save_as", path=path)
    before = data(a, "greedy")
    a("project.open", path=path)
    same("saved, reopened: the same, the deepest included", data(a, "greedy"), before)


def section_undo():
    d = folder("undo", NUMBER, CHECK)
    extension(d, "two", """
app.send("object.rename", {"id": ids[0], "name": "two"})
app.send("extension.data.set", {"token": token, "values": {"n": 1}})
app.send("extension.data.set", {"token": token, "values": {"n": 1}})
""", tool={"title": "Two"})
    extension(d, "failing", """
try: app.send("batch", {"commands": [{"cmd": "extension.data.set", "params": {"token": token, "values": {"n": 1}}},
                                     {"cmd": "object.rename", "params": {"id": ids[0], "name": "f"}}, {"cmd": "object.rename", "params": {"id": token, "name": "f"}}]})
except RuntimeError: pass
""", tool={"title": "Failing"})
    a = app(d)
    ids = make(a)
    states = [content(a)]
    a("tool.set", tool="extension:two")
    click(a, "two", id=ids[0])
    end = content(a)
    a("edit.undo")
    same("written outside a batch: its data is a step of its own, writing the same again is none", [names(a, ids)[0], data(a, "two")], ["two", {}])
    a("edit.undo")
    same("... its rename another", content(a), states[0])
    a("edit.redo"); a("edit.redo")
    same("... redone", content(a), end)
    a("edit.undo"); a("edit.undo")
    a("tool.set", tool="extension:failing")
    click(a, "failing", id=ids[0])
    a("edit.undo")
    same("a batch that fails on the way: one undo takes back what it had done", content(a), states[0])
    # Mixed with the hand, to the end and back.
    a("extension.panel.show", script=CHECK)
    live(a, CHECK)
    states = [content(a)]

    def step(f):
        f(); states.append(content(a))
    a("tool.set", tool="extension:" + NUMBER)

    def ticks(**v): tick(a, CHECK, **v); wait(lambda: all(data(a, CHECK).get(k) == x for k, x in v.items()))
    step(lambda: click(a, NUMBER, id=ids[0]))
    step(lambda: a("object.set_gain", ids=[ids[1]], db=-6))
    step(lambda: ticks(levels=True))
    step(lambda: click(a, NUMBER, id=ids[1]))
    step(lambda: a("object.remove", ids=[ids[2]]))
    step(lambda: ticks(stage="done"))
    for k in range(len(states) - 2, -1, -1):
        a("edit.undo")
        same("undone to step %d" % k, content(a), states[k])
    for k in range(1, len(states)):
        a("edit.redo")
        same("redone to step %d" % k, content(a), states[k])
    check("the panel shows the last", wait(lambda: ticked(a, CHECK)["stage"] == "done"))


def section_tabs():
    d = folder("tabs", NUMBER, CHECK)
    extension(d, "straggler", """
signal.signal(signal.SIGTERM, signal.SIG_IGN); signal.signal(signal.SIGPIPE, signal.SIG_DFL)
app.send("extension.data.get", {"token": token}); open(os.environ["OBJEKAT_EXTENSION_DIR"] + "/up", "w").close()
for k in range(3000):
    app.sock.sendall(json.dumps({"id": k, "cmd": "object.add", "params": {"path": %r, "lane": k %% 9, "start": k}}).encode() + b"\\n"); time.sleep(0.001)
""" % tone(), tool={"title": "Straggler"})
    a = app(d)
    ids = make(a)
    a("extension.panel.show", script=CHECK)
    live(a, CHECK)
    tick(a, CHECK, levels=True)
    wait(lambda: data(a, CHECK).get("levels"))
    a("tool.set", tool="extension:" + NUMBER)
    click(a, NUMBER, id=ids[0])
    one = content(a)
    a("tab.new")
    same("a new tab has nothing of them", [a("extension.project")[k] for k in ("panels", "stored")], [[], {}])
    j = make(a, "xy")
    click(a, NUMBER, id=j[0])
    same("its own count", [names(a, j), data(a, NUMBER)], [["01 x", "y"], {"next": 2}])
    two = content(a)
    a("tab.select", index=1)
    check("back: the panel comes back live", live(a, CHECK), panel(a, CHECK))
    same("... the project as it was", content(a), one)
    a("edit.undo")
    same("... and its undo", [names(a, ids), data(a, NUMBER), data(a, CHECK)], [["a", "b", "c"], {}, data(a, CHECK)])
    a("edit.redo")
    same("... and its redo", content(a), one)
    a("tab.select", index=2)
    same("the other too", content(a), two)
    check("... without a panel", a("extension.project")["panels"] == [])
    for k in range(6):
        a("tab.select", index=1 + k % 2)
    a("tab.select", index=1)
    live(a, CHECK)
    time.sleep(2.5)
    n = subprocess.run(["pgrep", "-f", os.path.join(d, CHECK)], capture_output=True, text=True).stdout.split()
    check("switched back and forth: one process of the panel, no more", len(n) == 1, n)


    # One that goes on writing, deaf, while the document changes under it.
    a("tool.set", tool="extension:straggler")
    a("extension.tool.click")
    up = os.path.join(d, "straggler", "up")
    check("one writes without a pause", wait(lambda: os.path.exists(up)) and wait(lambda: len(a("project.get_state")["items"]) > 5))
    a("tab.new")
    time.sleep(3)
    same("the document changes under it: nothing it writes lands in the next", [a("project.get_state")["items"], a("extension.project")["stored"]], [[], {}])
    a("tab.select", index=1)
    n = len(a("project.get_state")["items"]); time.sleep(0.5)
    check("... nor in the one it was in, from then on", len(a("project.get_state")["items"]) == n)


def section_anyhow():
    """Gestures at random against what they should have made, then undone and redone to the end, saved and reopened with and without."""
    seed = int(os.environ.get("SEED", random.randrange(10 ** 6)))
    rnd = random.Random(seed)
    print("seed %d" % seed)
    d = folder("anyhow", NUMBER, CHECK)
    away = folder("anyhow-away")
    a = app(d)
    ids = make(a, "abcde")
    path = os.path.join(WORK, "p4", "p.objekat")
    a("project.save_as", path=path)
    a("tool.set", tool="extension:" + NUMBER)
    a("extension.panel.show", script=CHECK)
    live(a, CHECK)
    states, at, bad = [content(a)], 0, 0
    for k in range(60):
        g = rnd.choice(["click", "click", "tick", "gain", "rename", "undo", "undo", "redo", "panel", "save"])
        if g == "click":
            a("extension.tool.click", id=rnd.choice(ids)); wait(lambda: not tool(a, NUMBER)["running"])
        elif g == "tick" and panel(a, CHECK) and live(a, CHECK):
            c, v = rnd.choice(["levels", "fades", "names"]), rnd.random() < 0.5
            now = ticked(a, CHECK)
            if (data(a, CHECK) or now).get(c, False) == v:
                continue
            tick(a, CHECK, **{c: v}); wait(lambda: data(a, CHECK).get(c) == v)
        elif g == "gain":
            a("object.set_gain", ids=[rnd.choice(ids)], db=round(rnd.uniform(-20, 5), 2))
        elif g == "rename":
            a("object.rename", id=rnd.choice(ids), name="r%d" % k)
        elif g in ("undo", "redo"):
            to = at + (1 if g == "redo" else -1)
            if not 0 <= to < len(states):
                continue
            a("edit." + g); at = to
            time.sleep(0.05)
        elif g == "panel":
            shown = panel(a, CHECK) is None
            a("extension.panel.show", script=CHECK, shown=shown)
            for s in states:                                                   # outside the undo: every step sees it as it is now
                e = (s.get("extensions") or {}).get(CHECK)
                if e: e["panel"]["open"] = shown
            if shown: live(a, CHECK)
        elif g == "save":
            a("project.save")
        else:
            continue
        now = content(a)
        if g not in ("undo", "redo", "save", "panel"):
            states[at + 1:] = [now]; at += 1
        ext = lambda s: {f: (e or {}).get("data") for f, e in (s.get("extensions") or {}).items() if (e or {}).get("data")}
        if [now["items"], ext(now)] != [states[at]["items"], ext(states[at])]:
            bad += 1; print("     gesture %d (%s): not the expected state" % (k, g))
    check("60 gestures: every one gives the state expected", bad == 0, bad)
    last = content(a)
    n = at
    for _ in range(n): a("edit.undo")
    same("undone to the end", [content(a)["items"], data(a, NUMBER), data(a, CHECK)], [states[0]["items"], {}, {}])
    for _ in range(n): a("edit.redo")
    same("redone to the end", content(a), last)
    a("project.save")
    kept = on_disk(path).get("extensions")
    for f in (NUMBER, CHECK): shutil.move(os.path.join(d, f), away)
    a("extension.reload"); a("project.open", path=path); a("project.save")
    same("without them: the same JSON", on_disk(path).get("extensions"), kept)
    for f in (NUMBER, CHECK): shutil.move(os.path.join(away, f), d)
    a("extension.reload"); a("project.open", path=path)
    same("with them again: the same project", content(a), last)


SECTIONS = [n[8:] for n in list(globals()) if n.startswith("section_")]
try:
    for name in WANT or SECTIONS:
        print("---- %s" % name)
        try:
            globals()["section_" + name]()
        except (ObjekatError, ConnectionError, OSError, TypeError, KeyError) as e:
            import traceback; traceback.print_exc(file=sys.stdout)
            check("%s runs to its end" % name, False, e)
finally:
    shutil.rmtree(WORK, ignore_errors=True)
print("%s" % ("ALL GOOD" if not ko else "%d FAILED" % ko))
sys.exit(1 if ko else 0)
