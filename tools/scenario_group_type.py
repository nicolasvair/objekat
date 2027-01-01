#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""A group is audio OR MIDI (docs/spec/modele/midi.md, M-MID-07, 46, 47, 50; E-MID-14).

  T1  the type at birth: empty MIDI clips -> midi; anything else -> audio; a MIDI input laid on the timeline -> midi;
      a sub-group of a MIDI group is MIDI
  T2  group.set_type: audio <-> midi, one undo point, nothing when it is already so
  T3  refusals, each with its reason and without a trace: a sound inside; an instrument left; several branches left;
      a sub-group of a MIDI group
  T4  turning to the other type drops the input of the old one, keeps the effects, undo gives both back
  T5  an instrument or a MIDI input on an audio group turns it to MIDI; on a group holding a sound: refused
  T6  a MIDI group refuses a sound even without an instrument
  T7  saved and reopened: the types stay
  T8  a project from before format 62: an instrument or a MIDI input -> midi, its sub-groups too, the others audio;
      a MIDI input over a sound -> audio, without it

    ./scenario_group_type.py /path/to/objekat.app

Headless, virtual card and MIDI. Exit: 0 if every assertion passes, 1 otherwise.
"""
import glob, json, math, os, struct, subprocess, sys, tempfile, time, wave
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) < 2:
    print(__doc__); sys.exit(2)
BIN = os.path.join(sys.argv[1], "Contents", "MacOS", "objekat")
WORK = tempfile.mkdtemp(prefix="objk-gtype-")
RESULTS = []


def check(label, ok, detail=""):
    RESULTS.append(bool(ok))
    print("  %s  %s%s" % ("ok  " if ok else "FAIL", label, "" if ok else "   -> %s" % (detail,)))


def tone():
    path = os.path.join(WORK, "tone.wav")
    w = wave.open(path, "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(48000)
    w.writeframes(b"".join(struct.pack("<h", int(8000 * math.sin(i * 0.0576))) for i in range(48000)))
    w.close()
    return path


sock = "/tmp/objk-gtype-%d.sock" % os.getpid()
proc = subprocess.Popen([BIN, "--headless", "--api", "--no-recent", "--language=en", "--virtual-audio",
                         "--virtual-midi", "--socket=" + sock], stdout=subprocess.DEVNULL,
                        stderr=subprocess.DEVNULL, env=dict(os.environ, OBJ_SKIP_REAL_CARD="1"))
for _ in range(240):
    if os.path.exists(sock):
        break
    time.sleep(0.25)
c = ObjekatClient(sock).connect()
try:
    wav = tone()
    dls = next(p for p in c.send("plugin.list_available", {"instruments_only": True})["plugins"]
               if p["name"] == "DLSMusicDevice")
    INST = {"identifier": dls["identifier"], "format": dls["format"]}
    vid = c.send("input.list.midi_inputs")["midi_inputs"][0]["id"]
    c.send("project.new")

    kind = lambda g: c.send("object.get", {"id": g}).get("group_type")
    depth = lambda: c.send("perf.census")["undo_depth"]
    state = lambda: json.dumps(c.send("project.get_state"), sort_keys=True)
    clip = lambda lane: c.send("midi.create_clip", {"start": lane * 3, "end": lane * 3 + 2, "lane": lane})["id"]
    sound = lambda lane: c.send("object.add", {"path": wav, "lane": lane, "start": lane * 3})["id"]
    group = lambda *ids: c.send("group.create", {"ids": list(ids)})["id"]
    insts = lambda g: [i["id"] for i in c.send("instrument.list", {"id": g})["instruments"]]

    def zone(g):
        return next((z for z in c.send("rec.status")["zones"] if z["id"] == g), None)

    def refused(label, reason, cmd, **p):
        before, d = state(), depth()
        got = None
        try:
            c.send(cmd, p)
        except ObjekatError as e:
            got = (e.code, (e.details or {}).get("reason"))
        check("%s: refused, %s" % (label, reason), got == ("invalid_state", reason), got)
        check("%s: nothing changed" % label, state() == before and depth() == d)

    print("\n── T1  at birth")
    m, a, mix = group(clip(0)), group(sound(1)), group(clip(2), sound(3))
    check("only empty MIDI clips: midi", kind(m) == "midi", kind(m))
    check("a sound: audio", kind(a) == "audio", kind(a))
    check("both: audio", kind(mix) == "audio", kind(mix))
    played = clip(4); c.send("instrument.set", {"id": played, **INST})
    check("a clip with its own instrument: audio", kind(group(played)) == "audio")
    sub = group(clip(5)); top = group(sub, clip(6))
    c.send("group.expand", {"id": top, "expanded": True})      # a closed group hides its children from object.get
    check("a MIDI group in a MIDI group", (kind(top), kind(sub)) == ("midi", "midi"), (kind(top), kind(sub)))
    c.send("group.expand", {"id": top, "expanded": False})     # its rows would shift the lanes below
    c.send("timesel.set", {"start": 40, "end": 42, "lanes": [7]})
    z = c.send("rec.drop", {"midi": vid, "lane": 7, "time": 41})["group"]
    c.send("timesel.clear")
    check("born of a MIDI input: midi", kind(z) == "midi", kind(z))

    print("\n── T2  the choice")
    d = depth()
    r = c.send("group.set_type", {"id": m, "type": "audio"})
    check("midi -> audio", r["type"] == "audio" and kind(m) == "audio", r)
    check("one undo point", depth() == d + 1)
    c.send("group.set_type", {"id": m, "type": "audio"})
    check("already so: no undo point", depth() == d + 1)
    c.send("edit.undo")
    check("undo: midi again", kind(m) == "midi")

    print("\n── T3  refusals")
    refused("a sound inside", "audioChild", "group.set_type", id=a, type="midi")
    c.send("group.expand", {"id": top, "expanded": True})
    refused("inside a MIDI group", "insideMIDIGroup", "group.set_type", id=sub, type="audio")
    c.send("group.expand", {"id": top, "expanded": False})
    c.send("instrument.set", {"id": m, **INST})
    refused("an instrument left", "instrumentLeft", "group.set_type", id=m, type="audio")
    c.send("instrument.add", {"id": m, **INST})
    c.send("instrument.remove", {"id": m})
    check("the instruments gone, the branches stay", insts(m) == []
          and c.send("instrument.list", {"id": m})["branches"] == [None, None])
    refused("several branches left", "branchesLeft", "group.set_type", id=m, type="audio")
    for _ in range(3):
        c.send("edit.undo")

    print("\n── T4  the input of the old type goes, the effects stay")
    fx = c.send("debug.add_test_plugin", {"host": z, "type": "gainTester", "gain_db": -6})["plugin"]
    has_fx = lambda g: fx in [p["id"] for p in c.send("plugin.list", {"host": g})["plugins"]]
    check("the zone listens to the MIDI input", zone(z) is not None and zone(z)["source"] == "midi", zone(z))
    c.send("group.set_type", {"id": z, "type": "audio"})
    check("audio: no input, the effect stays", zone(z) is None and has_fx(z))
    c.send("edit.undo")
    check("undo: the input is back", zone(z) is not None and zone(z)["source"] == "midi" and kind(z) == "midi" and has_fx(z))

    print("\n── T5  what turns an audio group to MIDI")
    e = group(clip(8)); c.send("group.set_type", {"id": e, "type": "audio"})
    c.send("instrument.set", {"id": e, **INST})
    check("an instrument laid: midi", kind(e) == "midi" and len(insts(e)) == 1, kind(e))
    c.send("edit.undo")
    check("... undo: audio, no instrument", kind(e) == "audio" and insts(e) == [])
    c.send("rec.assign", {"group": e, "midi": vid})
    check("a MIDI input given: midi", kind(e) == "midi" and zone(e)["source"] == "midi", zone(e))
    refused("an instrument over a sound", "audioChild", "instrument.set", id=a, **INST)
    refused("a MIDI input over a sound", "audioChild", "rec.assign", group=a, midi=vid)

    print("\n── T6  a MIDI group without instrument")
    loose = sound(9)
    refused("a sound into it", "audioChild", "group.reparent", ids=[loose], group=m, child_lane=3)
    refused("an audio input on it", "audioInput", "rec.assign", group=m, first=0, count=1)

    print("\n── T7  saved and reopened")
    c.send("group.set_type", {"id": e, "type": "audio"})
    path = os.path.join(WORK, "proj", "gt.objekat")
    c.send("project.save_as", {"path": path})
    c.send("group.expand", {"id": top, "expanded": True})
    want = {g: kind(g) for g in (m, a, mix, sub, top, z, e)}
    c.send("project.new"); c.send("project.open", {"path": path}); c.send("wait_idle", {"timeout_ms": 20000})
    c.send("group.expand", {"id": top, "expanded": True})
    got = {g: kind(g) for g in want}
    check("same types", got == want, (want, got))
    c.send("instrument.set", {"id": top, **INST})
    c.send("rec.assign", {"group": e, "midi": vid})
    c.send("project.save")

    print("\n── T8  a project from before format 62")
    files = [f for f in glob.glob(os.path.join(WORK, "proj", "**", "*"), recursive=True)
             if os.path.isfile(f) and open(f, "rb").read(1) == b"{"]
    found = False
    for f in files:
        doc = json.load(open(f))
        if not isinstance(doc, dict) or "items" not in doc:
            continue
        zone_input = []

        def strip(o):
            if isinstance(o, dict):
                if "groupType" in o:
                    del o["groupType"]; globals()["found"] = True
                if isinstance(o.get("recordMidiInput"), dict):
                    zone_input.append(o["recordMidiInput"])
                for v in o.values():
                    strip(v)
            elif isinstance(o, list):
                for v in o:
                    strip(v)

        def give(o):
            # A MIDI input over a sound: what an older build allowed.
            if isinstance(o, dict):
                if str(o.get("id", "")).upper() == a.upper():
                    o["recordMidiInput"] = zone_input[0]
                for v in o.values():
                    give(v)
            elif isinstance(o, list):
                for v in o:
                    give(v)
        strip(doc); give(doc)
        doc["version"] = 61
        json.dump(doc, open(f, "w"))
    check("the file holds the types (this check would prove nothing without)", found, files)
    c.send("project.new"); c.send("project.open", {"path": path}); c.send("wait_idle", {"timeout_ms": 20000})
    c.send("group.expand", {"id": top, "expanded": True})
    check("an instrument: midi, its sub-group too", (kind(top), kind(sub)) == ("midi", "midi"), (kind(top), kind(sub)))
    check("a MIDI input: midi", kind(z) == "midi" and kind(e) == "midi", (kind(z), kind(e)))
    check("neither: audio, MIDI clips or not", (kind(m), kind(mix)) == ("audio", "audio"), (kind(m), kind(mix)))
    check("a MIDI input over a sound: audio, without it", kind(a) == "audio" and zone(a) is None, (kind(a), zone(a)))
finally:
    c.close(); proc.terminate()
print("\n%d / %d" % (sum(RESULTS), len(RESULTS)))
sys.exit(0 if RESULTS and all(RESULTS) else 1)
