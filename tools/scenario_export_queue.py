#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The export queue: freeze the project, render later from the frozen copy.

What this asserts, with no screen (every comparison is on the `data` chunk of a 24-bit WAV, undithered,
built-in plugins only: the `bext` chunk carries a date and the dither is random):

  A  THE KEY TEST. Reference R0 = an export on a copy (`background: true`, the path the queue uses),
     plus a DIRECT export compared by RMS (accepted not to be identical). The queue is paused, project A
     is added, then A is edited (gain, move, a plugin parameter), a tab B is made, filled and added, A
     is edited again, the queue resumes. Expected: hash(A's element) = R0 and hash(B's element) = RB, and
     a guard against an empty test: an export of A NOW differs from R0.
  B  No pollution between elements: a delay with feedback; element X = a span that cuts the delay's tail,
     element Y = the whole project; hash(Y) = the same project exported alone. A regions batch of three
     is ONE element and hash(region 2) = the export of that region alone.
  C  Collisions: two adds aimed at Mix.wav and mix.wav → the second is renamed " (2)" and announced.
  D  Steering: remove, move (the real order of execution, by started_at), clear (snapshot_count back to 0),
     cancel_current on a running element (cancelled, no `.objekat-export-*`, the following ones done),
     `export.cancel` does the same, `clear {cancel_current: true}` empties everything.
  E  Overwrite: policy no → the add is refused with ONE journalled question; yes → it goes through and
     nothing is asked at render time.
  F  Deferred failures: a folder deleted after the add → `failed` with a message and ONE summary at the end
     of the queue; a source file moved after the add → `failed` (sourceMissing).
  G  The rules around it: `export.run` refused while the queue is active, accepted while it is paused or
     empty; `wait_idle` returns with a paused queue that holds elements, and names "export queue" while it
     runs; `tab.select` works while an element renders.
  H  Leaks and windows: `snapshot_count` = 0 at the end of every block; no window on the headless pid.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --language=en \\
        --socket=/tmp/o.sock
    ./scenario_export_queue.py /tmp/o.sock /tmp/trial-queue

`--language=en` matters: file names and messages are compared in English.

Exit: 0 if everything passes, 1 if one assertion failed.
"""

import sys, os, time, struct, hashlib, shutil, wave, array, subprocess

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


def check(label, ok, detail=""):
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s  %s" % (label, detail))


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


def data_chunk(path):
    """The bytes of the `data` chunk of a RIFF/WAVE file (the `bext` chunk carries a date)."""
    with open(path, "rb") as f:
        b = f.read()
    assert b[:4] == b"RIFF" and b[8:12] == b"WAVE", "not a WAV: %s" % path
    i = 12
    while i + 8 <= len(b):
        cid, size = b[i:i + 4], struct.unpack("<I", b[i + 4:i + 8])[0]
        if cid == b"data":
            return b[i + 8:i + 8 + size]
        i += 8 + size + (size & 1)
    raise RuntimeError("no data chunk in %s" % path)


def dhash(path):
    return hashlib.sha256(data_chunk(path)).hexdigest()


def rms(path):
    raw = data_chunk(path)
    n = len(raw) // 3
    if n == 0:
        return 0.0
    acc = 0.0
    for i in range(0, n * 3, 3):
        v = int.from_bytes(raw[i:i + 3], "little", signed=True) / 8388608.0
        acc += v * v
    return (acc / n) ** 0.5


def leftovers(folder):
    try:
        return [f for f in os.listdir(folder) if f.startswith(".objekat-export")]
    except FileNotFoundError:
        return []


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

    def qlist():
        return cmd("export.queue.list")

    def item(item_id):
        return [i for i in qlist()["items"] if i["id"] == item_id][0]

    def qwait(item_id=None, timeout_ms=120000):
        if item_id:
            return cmd("export.queue.wait", id=item_id, timeout_ms=timeout_ms)
        return cmd("export.queue.wait", timeout_ms=timeout_ms)

    def fresh_queue():
        """An empty, running queue with nothing frozen (and the proof of it)."""
        try:
            cmd("export.queue.resume")
            cmd("export.queue.clear", cancel_current=True)
            qwait()
        except ObjekatError:
            pass
        cmd("export.queue.clear")
        cmd("export.queue.resume")

    def direct(path, background, **extra):
        r = cmd("export.run", path=path, format="wav", sample_rate=48000, bit_depth=24, dithering=False,
                background=background, **extra)
        cmd("job.wait", id=r["job_id"], timeout_ms=120000)
        return path

    def add(path, **extra):
        return cmd("export.queue.add", path=path, format="wav", sample_rate=48000, bit_depth=24,
                   dithering=False, **extra)

    def build(folder, name, starts=(1.0, 3.0, 5.0)):
        os.makedirs(folder, exist_ok=True)
        p = os.path.join(folder, name + ".objekat")
        cmd("project.new")
        cmd("project.save_as", path=p)
        ids = []
        for lane, start in enumerate(starts):
            ids.append(cmd("object.add", path=BIP, lane=lane, start=start)["id"])
        return p, ids

    cmd("app.set_dialog_policy", policy="assume_yes")
    check("--no-recent honoured", cmd("app.info").get("records_recent_projects") is False)
    check("starts empty: no snapshot, queue not active",
          qlist()["snapshot_count"] == 0 and qlist()["active"] is False and qlist()["items"] == [])

    # ═════════════════════════════ A — the key test ═════════════════════════════
    DIR_A = os.path.join(WORK, "a")
    A_PATH, a_ids = build(DIR_A, "A")
    dly = cmd("plugin.add", host=a_ids[0], identifier="delay")["plugin"]["id"]
    params = cmd("plugin.get_params", plugin=dly)["params"]
    # Whatever the delay's parameter layout: push the first one up, so that the tail is audible.
    cmd("plugin.set_param", plugin=dly, index=0, value=params[0]["min"] + (params[0]["max"] - params[0]["min"]) * 0.5)
    tab_a = [t for t in cmd("tab.list")["tabs"] if t["active"]][0]["id"]

    R0 = direct(os.path.join(DIR_A, "R0.wav"), True)
    R0d = direct(os.path.join(DIR_A, "R0d.wav"), False)
    r0, r0d = rms(R0), rms(R0d)
    check("A: reference has signal", r0 > 1e-4, r0)
    check("A: a direct render is close to the copy's by RMS (not identical, accepted)",
          abs(r0 - r0d) <= 0.05 * max(r0, 1e-9), "%g vs %g" % (r0, r0d))

    cmd("export.queue.pause")
    check("A: paused queue is not active", qlist()["paused"] is True and qlist()["active"] is False)
    qa_path = os.path.join(DIR_A, "QA.wav")
    ra = add(qa_path)
    check("A: add answers an item, position 0, one frozen copy",
          ra.get("position") == 0 and qlist()["snapshot_count"] == 1 and ra["files"] and ra["renamed"] == [], ra)
    st = item(ra["item_id"])
    check("A: the element waits", st["state"] == "pending" and st["started_at"] is None, st)
    idle = cmd("wait_idle", timeout_ms=3000)
    check("G: wait_idle returns with a paused queue holding an element", idle["idle"] is True, idle)
    check("G: export.run is accepted while the queue is paused",
          os.path.exists(direct(os.path.join(DIR_A, "paused-direct.wav"), True)))

    cmd("object.set_gain", ids=[a_ids[1]], db=-12)
    cmd("object.move", id=a_ids[2], lane=2, start=6.5)
    cmd("plugin.set_param", plugin=dly, index=0, value=params[0]["min"])
    Rnow = direct(os.path.join(DIR_A, "Rnow.wav"), True)
    check("A (guard): an export of A NOW differs from R0", dhash(Rnow) != dhash(R0))

    tab_b = cmd("tab.new")["id"]
    DIR_B = os.path.join(WORK, "b")
    os.makedirs(DIR_B)
    B_PATH = os.path.join(DIR_B, "B.objekat")
    cmd("project.save_as", path=B_PATH)
    for lane, start in enumerate([0.5, 2.0]):
        cmd("object.add", path=BIP, lane=lane, start=start)
    RB = direct(os.path.join(DIR_B, "RB.wav"), True)
    rb = add(os.path.join(DIR_B, "QB.wav"))
    check("A: B is added, the project name follows its tab", rb["project"] and rb["position"] == 1, rb)
    cmd("object.add", path=BIP, lane=2, start=4.0)           # edits B after its freeze

    cmd("tab.select", id=tab_a)
    cmd("object.set_gain", ids=[a_ids[0]], db=-24)
    check("A: both frozen, two copies held", qlist()["snapshot_count"] == 2)

    cmd("export.queue.resume")
    caught = None
    for _ in range(200):
        L = qlist()
        if L["current"]:
            caught = L["current"]
            break
        time.sleep(0.01)
    if caught:
        try:
            cmd("tab.select", id=tab_b)
            cmd("tab.select", id=tab_a)
            check("G: tab.select works while an element renders", True)
        except ObjekatError as e:
            check("G: tab.select works while an element renders", False, e.code)
    else:
        print("..    G: no element caught running (too fast): tab.select-while-running not exercised")
    qwait()
    ia, ib = item(ra["item_id"]), item(rb["item_id"])
    check("A: both elements are done", ia["state"] == "done" and ib["state"] == "done", (ia, ib))
    check("A: hash(A's element) = R0 (A as it was frozen)", dhash(qa_path) == dhash(R0))
    check("A: hash(B's element) = RB (B as it was frozen)", dhash(os.path.join(DIR_B, "QB.wav")) == dhash(RB))
    check("A: run in order of addition", ia["started_at"] <= ib["started_at"], (ia["started_at"], ib["started_at"]))
    check("A: nothing left frozen, no working file",
          qlist()["snapshot_count"] == 0 and leftovers(DIR_A) == [] and leftovers(DIR_B) == [])
    cmd("tab.close", id=tab_b, discard=True)
    cmd("tab.select", id=tab_a)

    # ═════════════════════════════ B — no pollution ═════════════════════════════
    fresh_queue()
    cmd("plugin.set_param", plugin=dly, index=0, value=params[0]["min"] + (params[0]["max"] - params[0]["min"]) * 0.5)
    cmd("object.set_gain", ids=[a_ids[0]], db=0)
    refY = direct(os.path.join(DIR_A, "refY.wav"), True)
    cmd("export.queue.pause")
    x = add(os.path.join(DIR_A, "X.wav"), range="inout", start=1.1, end=1.5)
    y = add(os.path.join(DIR_A, "Y.wav"))
    cmd("export.queue.resume")
    qwait()
    check("B: both done", item(x["item_id"])["state"] == "done" and item(y["item_id"])["state"] == "done")
    check("B: hash(Y) = the whole project exported alone", dhash(os.path.join(DIR_A, "Y.wav")) == dhash(refY))
    check("B: X is short (a span), Y is whole",
          os.path.getsize(os.path.join(DIR_A, "X.wav")) < os.path.getsize(os.path.join(DIR_A, "Y.wav")) // 2)
    check("B: no frozen copy left", qlist()["snapshot_count"] == 0)

    lane = cmd("marker_lane.create", name="Takes")["lane"]
    regs = [cmd("marker.add", lane=lane, at=a, duration=1.4, name=n)["marker"]
            for a, n in [(0.5, "One"), (2.5, "Two"), (4.5, "Three")]]
    ref_dir = os.path.join(WORK, "ref-regions")
    q_dir = os.path.join(WORK, "q-regions")
    os.makedirs(ref_dir); os.makedirs(q_dir)
    rr = cmd("export.run", scope="regions", regions=[regs[1]], folder=ref_dir, format="wav", sample_rate=48000,
             bit_depth=24, dithering=False, background=True)
    cmd("job.wait", id=rr["job_id"], timeout_ms=120000)
    cmd("export.queue.pause")
    g = cmd("export.queue.add", scope="regions", regions=regs, folder=q_dir, format="wav", sample_rate=48000,
            bit_depth=24, dithering=False)
    check("B: a regions batch is ONE element with three files", len(g["files"]) == 3 and qlist()["snapshot_count"] == 1, g)
    cmd("export.queue.resume")
    qwait()
    gi = item(g["item_id"])
    check("B: the batch element is done, 3 files, batch counters",
          gi["state"] == "done" and (gi["batch"] or {}).get("done") == 3, gi)
    check("B: hash(region 2) = that region exported alone",
          dhash(os.path.join(q_dir, "Two.wav")) == dhash(os.path.join(ref_dir, "Two.wav")))
    check("B: no frozen copy left", qlist()["snapshot_count"] == 0)
    for m in regs:
        cmd("marker.remove", lane=lane, marker=m)

    # ═════════════════════════════ C — collisions ═════════════════════════════
    fresh_queue()
    cmd("export.queue.pause")
    c1 = add(os.path.join(DIR_A, "Mix.wav"))
    c2 = add(os.path.join(DIR_A, "mix.wav"))
    check("C: the first keeps its name, the second is renamed and announced",
          c1["renamed"] == [] and len(c2["renamed"]) == 1 and "(2)" in c2["renamed"][0]["to"], (c1, c2))
    cmd("export.queue.resume")
    qwait()
    names = os.listdir(DIR_A)
    check("C: two files were written", sum(1 for n in names if n.lower().startswith("mix")) >= 2, names)

    # ═════════════════════════════ D — steering ═════════════════════════════
    fresh_queue()
    cmd("export.queue.pause")
    d1 = add(os.path.join(DIR_A, "d1.wav"))
    d2 = add(os.path.join(DIR_A, "d2.wav"))
    d3 = add(os.path.join(DIR_A, "d3.wav"))
    cmd("export.queue.move", id=d3["item_id"], to=0)
    order = [i["id"] for i in qlist()["items"]]
    check("D: move puts d3 first", order[0] == d3["item_id"], order)
    check("D: move out of bounds is bad_params", refused("bad_params", "export.queue.move", id=d1["item_id"], to=9)[0])
    cmd("export.queue.remove", id=d2["item_id"])
    check("D: remove drops one frozen copy", qlist()["snapshot_count"] == 2 and len(qlist()["items"]) == 2)
    check("D: remove of an unknown id is not_found",
          refused("not_found", "export.queue.remove", id="00000000-0000-0000-0000-000000000000")[0])
    cmd("export.queue.resume")
    qwait()
    L = qlist()
    started = {i["id"]: i["started_at"] for i in L["items"]}
    check("D: the real order is the moved order", started[d3["item_id"]] <= started[d1["item_id"]], started)
    check("D: remove of a finished element works", cmd("export.queue.remove", id=d1["item_id"])["removed"] is True)

    cmd("export.queue.pause")
    add(os.path.join(DIR_A, "e1.wav")); add(os.path.join(DIR_A, "e2.wav"))
    check("D: two frozen copies", qlist()["snapshot_count"] == 2)
    cmd("export.queue.clear")
    check("D: clear brings snapshot_count back to 0", qlist()["snapshot_count"] == 0)
    cmd("export.queue.resume")

    # A long element (96 kHz, 10 minutes of mostly nothing) to cancel while it runs.
    long_dir = os.path.join(WORK, "long")
    tab_long = cmd("tab.new")["id"]
    LP, lids = build(long_dir, "Long", starts=(1.0, 600.0))
    cmd("export.queue.pause")

    def add_long(name, **kw):
        return cmd("export.queue.add", path=os.path.join(long_dir, name), format="wav", sample_rate=96000,
                   bit_depth=24, dithering=False, **kw)

    l1 = add_long("L1.wav"); l2 = add(os.path.join(long_dir, "L2.wav"), range="inout", start=0.0, end=2.0)
    l3 = add(os.path.join(long_dir, "L3.wav"), range="inout", start=0.0, end=2.0)
    cmd("export.queue.resume")
    running = None
    for _ in range(600):
        if qlist()["current"] == l1["item_id"]:
            running = True
            break
        time.sleep(0.01)
    if running:
        check("G: export.run is refused while the queue is active",
              refused("invalid_state", "export.run", path=os.path.join(long_dir, "no.wav"), format="wav")[0])
        try:
            cmd("wait_idle", timeout_ms=100)
            check("G: wait_idle names the export queue while it runs", False, "it answered idle")
        except ObjekatError as e:
            flight = (e.details or {}).get("in_flight", [])
            check("G: wait_idle names the export queue while it runs",
                  e.code == "timeout" and any("export queue" in s for s in flight), (e.code, flight))
        # The window is not refused over a queue element: it opens (a STATE here, headless), the column shows it.
        cmd("export.panel", open=False)
        try:
            opened = cmd("export.panel", open=True)
            st = cmd("export.status")
            check("G: export.panel {open: true} over a queue element is accepted (panel_open, no refusal)",
                  opened.get("open") is True and st.get("panel_open") is True
                  and st.get("queue_item_id") == l1["item_id"], (opened, st))
        except ObjekatError as e:
            check("G: export.panel {open: true} over a queue element is accepted (panel_open, no refusal)",
                  False, e.code)
        cmd("export.panel", open=False)
        cmd("export.queue.cancel_current")
        qwait()
        i1 = item(l1["item_id"])
        check("D: cancel_current → cancelled", i1["state"] == "cancelled", i1)
        check("D: the next ones are done", item(l2["item_id"])["state"] == "done" and item(l3["item_id"])["state"] == "done")
        check("D: no working file left", leftovers(long_dir) == [], leftovers(long_dir))

        # A DIRECT render, the window closed then asked for: it shows THAT render again, settings untouched.
        dpath = os.path.join(long_dir, "Direct.wav")
        dr = cmd("export.run", path=dpath, format="wav", sample_rate=96000, bit_depth=24, dithering=False)
        cmd("export.panel", open=False)
        st0 = cmd("export.status")
        if st0.get("running"):
            opened = cmd("export.panel", open=True)
            st = cmd("export.status")
            check("G: export.panel {open: true} over a direct render shows that render again",
                  opened.get("open") is True and st.get("panel_open") is True and st.get("running") is True
                  and st.get("destination") == st0.get("destination") and "queue_item_id" not in st, (opened, st))
            try:
                cmd("export.cancel")
            except ObjekatError:
                pass
        else:
            print("..    G: the direct render finished before the panel could be asked for (not exercised)")
        try:
            cmd("job.wait", id=dr["job_id"], timeout_ms=120000)
        except ObjekatError:
            pass
        cmd("export.panel", open=False)
    else:
        print("..    D: the long element was never caught running (finished too fast): cancel not exercised")
        qwait()

    cmd("export.queue.pause")
    add_long("L4.wav")
    add(os.path.join(long_dir, "L5.wav"), range="inout", start=0.0, end=2.0)
    add(os.path.join(long_dir, "L6.wav"), range="inout", start=0.0, end=2.0)
    cmd("export.queue.resume")
    for _ in range(600):
        if qlist()["current"]:
            break
        time.sleep(0.01)
    if qlist()["current"]:
        try:
            cmd("export.cancel")
            check("D: export.cancel cancels the running element", True)
        except ObjekatError as e:
            check("D: export.cancel cancels the running element", False, e.code)
        cmd("export.queue.clear", cancel_current=True)
        qwait()
        check("D: clear {cancel_current} empties everything", qlist()["items"] == [] and qlist()["snapshot_count"] == 0, qlist())
    else:
        print("..    D: second long block not caught running")
        qwait()
    check("D: no working file left (second block)", leftovers(long_dir) == [])
    cmd("tab.close", id=tab_long, discard=True)
    cmd("tab.select", id=tab_a)
    shutil.rmtree(long_dir, ignore_errors=True)

    # ═════════════════════════════ E — overwrite ═════════════════════════════
    fresh_queue()
    exists = os.path.join(DIR_A, "exists.wav")
    shutil.copy(R0, exists)
    cmd("app.dialogs", clear=True)
    cmd("app.set_dialog_policy", policy="assume_no")
    ok, detail = refused("engine_error", "export.queue.add", path=exists, format="wav", sample_rate=48000,
                         bit_depth=24, dithering=False)
    check("E: policy no → the add is refused", ok, detail)
    d = cmd("app.dialogs", clear=True)
    n_questions = len(d.get("dialogs", d.get("entries", [])))
    check("E: nothing frozen, nothing added, ONE question journalled",
          qlist()["items"] == [] and qlist()["snapshot_count"] == 0 and n_questions == 1, (n_questions, d))
    cmd("app.set_dialog_policy", policy="assume_yes")
    eadd = add(exists)
    cmd("app.dialogs", clear=True)
    qwait()
    d = cmd("app.dialogs")
    check("E: policy yes → added, done, and nothing asked at render time",
          item(eadd["item_id"])["state"] == "done" and len(d.get("dialogs", d.get("entries", []))) == 0, d)

    # ═════════════════════════════ F — deferred failures ═════════════════════════════
    fresh_queue()
    cmd("app.dialogs", clear=True)
    gone = os.path.join(WORK, "gone")
    os.makedirs(gone)
    cmd("export.queue.pause")
    f1 = add(os.path.join(gone, "f1.wav"))
    src = os.path.join(WORK, "src.wav")
    shutil.copy(BIP, src)
    cmd("object.add", path=src, lane=5, start=0.2)
    f2 = add(os.path.join(DIR_A, "f2.wav"))
    shutil.rmtree(gone)
    os.remove(src)
    cmd("export.queue.resume")
    qwait()
    i1, i2 = item(f1["item_id"]), item(f2["item_id"])
    check("F: a folder deleted after the add → failed with a message",
          i1["state"] == "failed" and i1["message"], i1)
    check("F: a source moved after the add → failed (source missing)",
          i2["state"] == "failed" and i2["message"], i2)
    d = cmd("app.dialogs", clear=True)
    check("F: ONE summary for the whole queue, no alert per element",
          len(d.get("dialogs", d.get("entries", []))) == 1, d)
    check("F: the summary is kept for export.queue.list", bool(qlist()["summary"]))
    check("F: no frozen copy left", qlist()["snapshot_count"] == 0)

    # ═════════════════════════════ H — windows ═════════════════════════════
    pid = pid_for_socket(SOCK)
    wins = window_count_for_pid(pid) if pid else None
    if wins is None:
        print("..    window check skipped (no Quartz, or no pid)")
    else:
        check("H: no window on the headless pid", wins == 0, wins)
    check("H: the queue ends empty of frozen copies", qlist()["snapshot_count"] == 0)

print("")
if fails:
    print("%d FAILURE(S):" % len(fails))
    for f in fails:
        print("  - " + f)
    sys.exit(1)
print("ALL PASS")
sys.exit(0)
