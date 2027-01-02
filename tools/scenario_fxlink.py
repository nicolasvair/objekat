#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""FX links (bins of shared plugins) — a scenario that ASSERTS rather than replaying.

    # 1. launch the app with the API, on a SHORT socket (a system limit: 103 bytes).
    #    `--no-recent`: the throwaway project below does not enter "Recent projects".
    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock

    # 2. run
    ./scenario_fxlink.py /tmp/o.sock

What it is really out to prove, beyond the commands answering:

  • the members' instances MIRROR the bin: a parameter set on one host's instance arrives on the
    other's, and an instance keeps its id (a live plugin is never reloaded by an edit of the bin);
  • the DEFINITION rules: order, membership and on/off edited once reach every attached member,
    and a gesture aimed at a member's instance (`plugin.toggle`, `plugin.remove`) is a gesture on
    the definition;
  • DETACHING makes an independent copy (nothing propagates either way any more) and REATTACHING
    realigns the host on the bin — order, membership, output section, parameters;
  • ONE undo point per gesture, the registry restoring together with the chains;
  • the bin survives a save and a reopen, mirrors included;
  • and the half only an export can settle — the ENGINE followed, not just the model: a bin's level
    (a gain + pan + mute STAGE among its plugins since format 25 — a bin has no output section any
    more) and its common on/off are heard, per member, detached or not.

Exit: 0 if every assertion passes, 1 otherwise.
"""

import array, os, shutil, sys, tempfile, time, wave

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient, ObjekatError

if len(sys.argv) != 2:
    print(__doc__)
    sys.exit(2)

SOCK = sys.argv[1]
BIP = os.path.join(HERE, "fixtures", "bip.wav")
TMP = tempfile.mkdtemp(prefix="fxlink_")

fails = []
total = 0


def check(label, ok, detail=""):
    global total
    total += 1
    if ok:
        print("ok    " + label)
    else:
        fails.append(label)
        print("FAIL  %s   %s" % (label, detail))


def wav_peak(path):
    with wave.open(path, "rb") as w:
        sw, raw = w.getsampwidth(), w.readframes(w.getnframes())
    if sw == 2:
        a = array.array("h"); a.frombytes(raw)
        return max(abs(v) for v in a) / 32768.0 if len(a) else 0.0
    if sw == 3:
        peak = 0
        for i in range(0, len(raw) - 2, 3):
            v = abs(int.from_bytes(raw[i:i + 3], "little", signed=True))
            peak = max(peak, v)
        return peak / 8388608.0
    raise RuntimeError("unexpected sample width %d" % sw)


try:
    with ObjekatClient(SOCK) as c:
        def cmd(_name, **params):
            return c.send(_name, params or None)

        def refused(_name, **params):
            try:
                c.send(_name, params or None)
                return None
            except ObjekatError as e:
                return e.code

        def idle():
            cmd("wait_idle", timeout_ms=30000)

        # A plugin id is unique in the project (an in-app path that minted a copy without fresh ids
        # would break it, and the engine can hold one instance per key). DEBUG builds only.
        has_audit = refused("debug.plugin_id_audit") is None

        def audit_clean(phase):
            if not has_audit:
                return
            a = cmd("debug.plugin_id_audit")
            check("no duplicated plugin id %s" % phase,
                  a["count"] == 0 and a["engine_foreign_refusals"] == 0, str(a))

        info = cmd("app.info")
        check("--no-recent honoured", info.get("records_recent_projects") is False)
        cmd("app.set_dialog_policy", policy="assume_yes")
        cmd("project.new")
        check("a fresh project has no bin", cmd("fxlink.list")["count"] == 0)

        def add(host, ident):
            return cmd("plugin.add", host=host, identifier=ident, format="TracktionInternal")["plugin"]["id"]

        def chain(host):
            return cmd("plugin.list", host=host)["plugins"]

        def block_of(host):
            return next(p for p in chain(host) if p.get("is_fx_block"))

        def inst_ids(host):
            return [p["id"] for p in block_of(host)["plugins"]]

        def defs(link):
            return [d["id"] for d in cmd("fxlink.get", link=link)["plugins"]]

        def param(plugin, index):
            return cmd("plugin.get_params", plugin=plugin)["params"][index]["value"]

        def member(link, host):
            return next(m for m in cmd("fxlink.get", link=link)["members"] if m["host"] == host)

        # A bin's level is a gain + pan + mute stage among its plugins (format 25). Laid in the
        # host's block: in an attached bin it joins the definition, every member gets an instance.
        def add_bin_stage(host, **values):
            return cmd("plugin.add_gain_stage", host=host, face="gain_pan_mute",
                       series={"block": block_of(host)["id"]}, **values)

        def bin_stage(host):
            return next(p for p in block_of(host)["plugins"] if p.get("gain_stage"))["id"]

        def stage(pid):
            return cmd("plugin.gain_stage", plugin=pid)

        def wait_stage(pid, gain_db, muted=None, timeout=5.0):
            # the mirror carries a set to the other members asynchronously
            dl = time.time() + timeout
            while True:
                s_ = stage(pid)
                if abs(s_["gain_db"] - gain_db) < 1e-3 and (muted is None or s_["muted"] is muted):
                    return s_
                if time.time() > dl:
                    return s_
                time.sleep(0.1)

        A = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        B = cmd("object.add", path=BIP, lane=1, start=0)["id"]
        C = cmd("object.add", path=BIP, lane=2, start=0)["id"]
        eqA = add(A, "4bandEq")
        revA = add(A, "reverb")
        tail = add(A, "chorus")                     # stays OUTSIDE the bin, after it

        # ── creation ────────────────────────────────────────────────────────
        L = cmd("fxlink.create", host=A, plugins=[eqA, revA], name="Bin")
        LID = L["id"]
        check("the bin carries the chosen name", L["name"] == "Bin")
        check("its definition holds the two plugins, in order",
              [d["identifier"] for d in L["plugins"]] == ["4bandEq", "reverb"])
        ch = chain(A)
        check("the chain is now [block, chorus]",
              [p.get("is_fx_block", False) for p in ch] == [True, False] and ch[1]["id"] == tail,
              str([(p["name"], p.get("is_fx_block")) for p in ch]))
        check("the host's instances KEEP their ids (nothing reloaded)", inst_ids(A) == [eqA, revA])
        check("each instance names its definition plugin",
              [p["link_group"] for p in block_of(A)["plugins"]] == defs(LID))
        check("the host is a member", member(LID, A)["detached"] is False)

        # refusals
        check("a plugin already in a bin cannot enter another",
              refused("fxlink.create", host=A, plugins=[eqA]) == "invalid_state")
        check("an unknown host is refused", refused("fxlink.create", host="00000000-0000-0000-0000-000000000000",
                                                    plugins=[eqA]) == "not_found")

        # ── attaching, and the mirror ───────────────────────────────────────
        cmd("fxlink.attach", link=LID, host=B)
        idle()
        check("B holds a block of the bin", len(cmd("fxlink.get", link=LID)["members"]) == 2)
        bi = inst_ids(B)
        check("B's instances are its OWN (ids differ from A's)",
              len(bi) == 2 and not set(bi) & set(inst_ids(A)))
        check("B's block is in B's chain, alone", len(chain(B)) == 1 and chain(B)[0].get("is_fx_block"))

        WET = 2     # reverb 'Wet Level'
        v0 = param(bi[1], WET)
        cmd("plugin.set_param", plugin=revA, index=WET, value=0.8)
        idle()
        check("a parameter set on A arrives on B", abs(param(bi[1], WET) - 0.8) < 1e-3,
              "%s" % param(bi[1], WET))
        cmd("plugin.set_param", plugin=bi[1], index=WET, value=0.15)
        idle()
        check("and the other way round", abs(param(revA, WET) - 0.15) < 1e-3, "%s" % param(revA, WET))

        cmd("fxlink.attach", link=LID, host=C)
        idle()
        ci = inst_ids(C)
        check("a NEW member is born with the bin's current state",
              abs(param(ci[1], WET) - 0.15) < 1e-3, "%s" % param(ci[1], WET))
        check("attaching twice changes nothing", len(cmd("fxlink.get", link=LID)["members"]) == 3
              and refused("fxlink.attach", link=LID, host=C) is None
              and len(cmd("fxlink.get", link=LID)["members"]) == 3)

        # ── the definition rules ────────────────────────────────────────────
        d_eq, d_rev = defs(LID)
        cmd("fxlink.move_plugin", link=LID, plugin=d_eq, index=1)
        idle()
        check("reordering the definition reorders EVERY member",
              defs(LID) == [d_rev, d_eq]
              and [p["identifier"] for p in block_of(A)["plugins"]] == ["reverb", "4bandEq"]
              and [p["identifier"] for p in block_of(B)["plugins"]] == ["reverb", "4bandEq"]
              and [p["identifier"] for p in block_of(C)["plugins"]] == ["reverb", "4bandEq"])
        check("and the instances keep their ids through it",
              inst_ids(A) == [revA, eqA] and inst_ids(B) == [bi[1], bi[0]])
        check("the mirror still holds after a reorder", (
            cmd("plugin.set_param", plugin=revA, index=WET, value=0.6),
            idle(), abs(param(bi[1], WET) - 0.6) < 1e-3)[2])

        cmd("edit.undo"); idle()
        check("ONE undo puts the order back everywhere",
              defs(LID) == [d_eq, d_rev] and inst_ids(A) == [eqA, revA])
        # the set_param above went through the mirror without an undo point: only the move undid.
        cmd("edit.redo"); idle()
        check("redo restores it", defs(LID) == [d_rev, d_eq])
        cmd("fxlink.move_plugin", link=LID, plugin=d_eq, index=0); idle()

        # on/off: the definition's, hot, and a gesture on an instance IS a gesture on it
        cmd("fxlink.set_plugin_enabled", link=LID, plugin=d_rev, enabled=False)
        check("bypassing a definition plugin bypasses every member's instance",
              all(not next(p for p in block_of(h)["plugins"] if p["link_group"] == d_rev)["enabled"]
                  for h in (A, B, C)))
        cmd("edit.undo")
        check("ONE undo brings it back", all(p["enabled"] for p in block_of(B)["plugins"]))
        cmd("plugin.toggle", host=B, plugin=bi[1])
        check("plugin.toggle on a member's instance reaches the definition and the other members",
              not next(d for d in cmd("fxlink.get", link=LID)["plugins"] if d["id"] == d_rev)["enabled"]
              and not next(p for p in block_of(A)["plugins"] if p["link_group"] == d_rev)["enabled"])
        cmd("edit.undo")

        # adding to the definition
        r = cmd("fxlink.add_plugin", link=LID, identifier="compressor", format="TracktionInternal")
        d_comp = r["definition"]
        idle()
        check("a plugin added to the bin reaches every member",
              all(len(block_of(h)["plugins"]) == 3 for h in (A, B, C))
              and all(block_of(h)["plugins"][-1]["identifier"] == "compressor" for h in (A, B, C)))
        check("...with no id of an existing instance disturbed", inst_ids(A)[:2] == [eqA, revA])
        cmd("plugin.remove", host=C, plugin=inst_ids(C)[2])
        idle()
        check("plugin.remove on a member's instance removes it from the bin, everywhere",
              d_comp not in defs(LID) and all(len(block_of(h)["plugins"]) == 2 for h in (A, B, C)))
        cmd("edit.undo"); idle()
        check("and ONE undo brings it back everywhere",
              d_comp in defs(LID) and all(len(block_of(h)["plugins"]) == 3 for h in (A, B, C)))
        cmd("fxlink.remove_plugin", link=LID, plugin=d_comp); idle()

        # a bin that is off is off everywhere
        cmd("fxlink.set_enabled", link=LID, enabled=False)
        check("the common on/off is the bin's", cmd("fxlink.get", link=LID)["enabled"] is False)
        cmd("edit.undo")
        check("and it is undoable", cmd("fxlink.get", link=LID)["enabled"] is True)

        # ── detaching: an independent copy ─────────────────────────────────
        cmd("plugin.set_param", plugin=revA, index=WET, value=0.5); idle()
        cmd("fxlink.detach", host=B, link=LID)
        idle()
        check("B is detached", member(LID, B)["detached"] is True)
        check("A and C still follow", member(LID, A)["detached"] is False and member(LID, C)["detached"] is False)
        check("B keeps its instances, same ids", set(inst_ids(B)) == set(bi))
        cmd("plugin.set_param", plugin=revA, index=WET, value=0.9); idle()
        cbi = next(p for p in block_of(B)["plugins"] if p["identifier"] == "reverb")["id"]
        check("a change in the bin no longer reaches the detached copy",
              abs(param(cbi, WET) - 0.5) < 1e-3, "%s" % param(cbi, WET))
        cmd("plugin.set_param", plugin=cbi, index=WET, value=0.2); idle()
        check("and the copy's change does not reach the bin", abs(param(revA, WET) - 0.9) < 1e-3)
        check("...while C, a member, still follows A",
              abs(param(next(p for p in block_of(C)["plugins"] if p["identifier"] == "reverb")["id"], WET) - 0.9) < 1e-3)
        check("an ATTACHED block has no on/off of its own (set_local_output refused)",
              refused("fxlink.set_local_output", host=A, link=LID, enabled=False) == "invalid_state")
        check("a bin has no output section any more: set_local_output refuses a gain",
              refused("fxlink.set_local_output", host=B, link=LID, gain_db=-3) == "bad_params")
        check("...and fxlink.set_output is gone",
              refused("fxlink.set_output", link=LID, gain_db=-3) is not None)

        # the definition is edited while B is away
        cmd("fxlink.move_plugin", link=LID, plugin=d_rev, index=0); idle()
        check("B, detached, does not follow the reorder (A: reverb first, B: unchanged)",
              [p["identifier"] for p in block_of(A)["plugins"]] == ["reverb", "4bandEq"]
              and [p["identifier"] for p in block_of(B)["plugins"]] == ["4bandEq", "reverb"],
              str([p["identifier"] for p in block_of(B)["plugins"]]))
        cmd("edit.undo"); idle()
        cmd("edit.undo"); idle()      # the detach itself... (the set_params are not undo points)
        check("undoing the detach reattaches B to the bin", member(LID, B)["detached"] is False, str(member(LID, B)))
        cmd("edit.redo"); idle()
        check("redo detaches it again", member(LID, B)["detached"] is True)

        # ── reattaching: the host realigns on the bin ──────────────────────
        cmd("fxlink.reattach", host=B, link=LID); idle()
        check("B follows again", member(LID, B)["detached"] is False)
        check("...and its order is the bin's",
              [p["identifier"] for p in block_of(B)["plugins"]] == [p["identifier"] for p in block_of(A)["plugins"]])
        rb = next(p for p in block_of(B)["plugins"] if p["identifier"] == "reverb")["id"]
        ra = next(p for p in block_of(A)["plugins"] if p["identifier"] == "reverb")["id"]
        check("...and it ADOPTED the group's settings (it aligns on the bin, not the reverse)",
              abs(param(rb, WET) - param(ra, WET)) < 1e-3 and abs(param(ra, WET) - 0.9) < 1e-3,
              "%s / %s" % (param(rb, WET), param(ra, WET)))
        cmd("plugin.set_param", plugin=ra, index=WET, value=0.33); idle()
        check("the mirror works again", abs(param(rb, WET) - 0.33) < 1e-3)

        # ── release / remove_block / delete ─────────────────────────────────
        cmd("fxlink.release", host=C, link=LID); idle()
        check("a released host keeps its plugins, inline and independent",
              [p["identifier"] for p in chain(C)] == [p["identifier"] for p in block_of(A)["plugins"]]
              and not any(p.get("is_fx_block") for p in chain(C)) and not any(p["linked"] for p in chain(C)))
        check("...and is no longer a member", len(cmd("fxlink.get", link=LID)["members"]) == 2)
        cmd("edit.undo"); idle()
        check("undo puts C back in the bin", len(cmd("fxlink.get", link=LID)["members"]) == 3)

        # a bin on a BUS
        STEM = cmd("stem.add", name="Voice", format="stereo")["id"]
        cmd("fxlink.attach", link=LID, host=STEM); idle()
        check("a bus can be a member", block_of(STEM)["link"] == LID and cmd("plugin.list", host=STEM)["is_stem"])
        sid = inst_ids(STEM)
        cmd("plugin.set_param", plugin=ra, index=WET, value=0.71); idle()
        srev = next(p for p in block_of(STEM)["plugins"] if p["identifier"] == "reverb")["id"]
        check("...and mirrors like an object", abs(param(srev, WET) - 0.71) < 1e-3, "%s" % param(srev, WET))
        cmd("fxlink.remove_block", host=STEM, link=LID); idle()
        check("remove_block drops the block and its instances only",
              not any(p.get("is_fx_block") for p in chain(STEM)) and len(cmd("fxlink.get", link=LID)["members"]) == 3)

        # ── save / reopen ───────────────────────────────────────────────────
        add_bin_stage(A, gain_db=-4.5, pan=0.25); idle()
        cmd("fxlink.rename", link=LID, name="Bus FX")
        cmd("fxlink.detach", host=C, link=LID); idle()
        cS = bin_stage(C)
        cmd("plugin.set_param", plugin=cS, index=0, value=-9.0)
        cmd("plugin.set_param", plugin=cS, index=2, value=1); idle()
        before = cmd("fxlink.get", link=LID)
        proj = os.path.join(TMP, "p.objekat")
        cmd("project.save_as", path=proj); idle()
        audit_clean("after the bin's life (create, attach, reorder, detach, release)")
        cmd("project.new")
        check("a new project starts with no bin", cmd("fxlink.list")["count"] == 0)
        cmd("project.open", path=proj); idle()
        after = cmd("fxlink.list")
        check("the bin is back", after["count"] == 1)
        g = after["links"][0]
        check("...with its name and definition, the gain + pan + mute stage among its plugins",
              g["name"] == "Bus FX"
              and [d["identifier"] for d in g["plugins"]] == [d["identifier"] for d in before["plugins"]]
              and "objGainPanMute" in [d["identifier"] for d in g["plugins"]],
              str(g))
        check("...its three members, C detached",
              len(g["members"]) == 3 and sum(1 for m in g["members"] if m["detached"]) == 1)
        att = [stage(bin_stage(m["host"])) for m in g["members"] if not m["detached"]]
        check("...the attached members' stage at -4.5 dB / pan 0.25",
              len(att) == 2 and all(abs(v["gain_db"] + 4.5) < 1e-4 and abs(v["pan"] - 0.25) < 1e-4
                                    and v["muted"] is False for v in att), str(att))
        det = [stage(bin_stage(m["host"])) for m in g["members"] if m["detached"]]
        check("...and C's own stage (-9 dB, muted)",
              len(det) == 1 and abs(det[0]["gain_db"] + 9.0) < 1e-4 and det[0]["muted"] is True, str(det))
        # the mirror was re-armed by the load
        a2 = next(m for m in g["members"] if not m["detached"])
        rr = [i for i in a2["instances"] if i["name"] == "Reverb"][0]["id"]
        others = [next(i for i in m["instances"] if i["name"] == "Reverb")["id"]
                  for m in g["members"] if not m["detached"] and m is not a2]
        cmd("plugin.set_param", plugin=rr, index=WET, value=0.44); idle()
        check("the mirror survives a save and a reopen",
              all(abs(param(o, WET) - 0.44) < 1e-3 for o in others) and others, "%s" % others)
        LID = g["id"]
        cmd("fxlink.reattach", link=LID, host=[m for m in g["members"] if m["detached"]][0]["host"]); idle()

        # delete
        cmd("fxlink.delete", link=LID); idle()
        check("deleting the bin leaves the plugins inline on every host",
              cmd("fxlink.list")["count"] == 0
              and all(not any(p.get("is_fx_block") for p in chain(h["id"])) for h in [{"id": A}, {"id": B}, {"id": C}]))
        cmd("edit.undo"); idle()
        check("...and ONE undo gives the bin back", cmd("fxlink.list")["count"] == 1)

        # remove everywhere (the ✕ menu's 4th choice, 12 Dec. 2026): blocks AND plugins go from every host
        hosts = [A, B, C]
        before_chains = {h: chain(h) for h in hosts}
        cmd("fxlink.remove_everywhere", link=LID); idle()
        check("removing the bin everywhere leaves no block and none of its plugins",
              cmd("fxlink.list")["count"] == 0
              and all(not any(p.get("is_fx_block") for p in chain(h)) for h in hosts)
              and all(len(chain(h)) == len(before_chains[h]) - 1 for h in hosts),
              str({h: [p.get("name") for p in chain(h)] for h in hosts}))
        cmd("edit.undo"); idle()
        check("...and ONE undo gives the bin back on every host",
              cmd("fxlink.list")["count"] == 1 and len(cmd("fxlink.get", link=LID)["members"]) == 3
              and all(len(chain(h)) == len(before_chains[h]) for h in hosts))

        # ── AUTOMATIC creation: a copy of plain plugins joins a bin ───────
        audit_clean("after the save / reopen and delete / undo phase")
        cmd("project.new")
        D = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        add(D, "4bandEq"); add(D, "reverb")
        check("plain plugins, no bin yet", cmd("fxlink.list")["count"] == 0
              and not any(p.get("is_fx_block") for p in chain(D)))

        def hosts_with_blocks():
            return [o["id"] for o in cmd("object.list")["objects"]
                    if any(p.get("is_fx_block") for p in chain(o["id"]))]

        def all_objects():
            return [o["id"] for o in cmd("object.list")["objects"]]

        # 1. a split
        r = cmd("object.split_at", ids=[D], seconds=0.3); idle()
        objs = all_objects()
        lst = cmd("fxlink.list")
        check("a split makes ONE bin", lst["count"] == 1, str(lst["count"]))
        check("...both halves carry its block (the ORIGINAL included)",
              len(objs) == 2 and sorted(hosts_with_blocks()) == sorted(objs), "%s / %s" % (objs, hosts_with_blocks()))
        check("...and the bin has both as attached members",
              len(lst["links"][0]["members"]) == 2 and not any(m["detached"] for m in lst["links"][0]["members"]))
        H1, H2 = objs
        w1 = [i for i in inst_ids(H1)]
        w2 = [i for i in inst_ids(H2)]
        check("...with as many instances as the definition, in its order, ids all distinct",
              len(w1) == 2 and len(w2) == 2 and not set(w1) & set(w2))
        check("the plain plugins were CONVERTED: nothing is left beside the block, no manual link written",
              all(len(chain(h)) == 1 and chain(h)[0].get("is_fx_block") for h in (H1, H2)),
              str([chain(h) for h in (H1, H2)]))
        rv1 = [p for p in block_of(H1)["plugins"] if p["name"] == "Reverb"][0]["id"]
        rv2 = [p for p in block_of(H2)["plugins"] if p["name"] == "Reverb"][0]["id"]
        cmd("plugin.set_param", plugin=rv1, index=WET, value=0.77); idle()
        check("the halves MIRROR each other", abs(param(rv2, WET) - 0.77) < 1e-3, "%s" % param(rv2, WET))
        cmd("edit.undo"); idle()
        check("ONE undo takes the split, the bin and the block away",
              len(all_objects()) == 1 and cmd("fxlink.list")["count"] == 0
              and not any(p.get("is_fx_block") for p in chain(D)), "%s" % chain(D))

        # 2. a duplicate
        cmd("object.duplicate", ids=[D]); idle()
        objs = all_objects()
        lst = cmd("fxlink.list")
        check("a duplicate joins a bin with the original",
              len(objs) == 2 and lst["count"] == 1 and len(lst["links"][0]["members"]) == 2
              and sorted(hosts_with_blocks()) == sorted(objs))
        cmd("edit.undo"); idle()
        check("...and one undo brings the plain chain back",
              len(all_objects()) == 1 and cmd("fxlink.list")["count"] == 0
              and not any(p.get("is_fx_block") for p in chain(D)))

        # 3. copy / paste
        cmd("selection.set", ids=[D])
        cmd("clipboard.copy")
        cmd("caret.set", lane=2, time=0.0)      # elsewhere: a paste over the source would replace it
        cmd("clipboard.paste"); idle()
        objs = all_objects()
        lst = cmd("fxlink.list")
        check("a paste joins a bin with its source",
              len(objs) == 2 and lst["count"] == 1 and len(lst["links"][0]["members"]) == 2
              and sorted(hosts_with_blocks()) == sorted(objs), str(lst["count"]))
        # a second paste: a member of some bin, never a broken chain
        cmd("caret.set", lane=4, time=0.0)
        cmd("clipboard.paste"); idle()
        check("a second paste is a healthy member too (every host holds ONE block)",
              len(all_objects()) == 3
              and all(len(chain(h)) == 1 and chain(h)[0].get("is_fx_block") for h in all_objects()))
        cmd("edit.undo"); cmd("edit.undo"); idle()
        check("two undos give the plain chain back",
              len(all_objects()) == 1 and cmd("fxlink.list")["count"] == 0
              and not any(p.get("is_fx_block") for p in chain(D)))

        # 4. the automatic bin survives a save and a reopen
        audit_clean("after automatic creation (split, duplicate, paste, ⌥-copy)")
        cmd("project.new")
        D = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        add(D, "4bandEq"); add(D, "reverb")
        cmd("object.split_at", ids=[D], seconds=0.3); idle()
        proj2 = os.path.join(TMP, "auto.objekat")
        cmd("project.save_as", path=proj2); idle()
        audit_clean("after the automatic bin's save and reopen (first reopen)")
        cmd("project.new")
        cmd("project.open", path=proj2); idle()
        lst = cmd("fxlink.list")
        check("the automatic bin survives a save and a reopen",
              lst["count"] == 1 and len(lst["links"][0]["members"]) == 2)

        # ── CROSS-PROJECT paste: the bin is recreated as a NEW one ────────
        audit_clean("after the automatic bin's save and reopen")
        cmd("project.new")
        cmd("tab.new"); idle()               # a second tab, then back to the first (index 1)
        cmd("tab.select", index=1); idle()
        S1 = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        S2 = cmd("object.add", path=BIP, lane=1, start=0)["id"]
        se, sr_ = add(S1, "4bandEq"), add(S1, "reverb")
        SRC = cmd("fxlink.create", host=S1, plugins=[se, sr_], name="Src bin")["id"]
        cmd("fxlink.attach", link=SRC, host=S2)
        add_bin_stage(S1, gain_db=-6.0); idle()
        cmd("selection.set", ids=[S1, S2])
        cmd("clipboard.copy")
        cmd("tab.select", index=2); idle()
        cmd("clipboard.paste"); idle()
        lst = cmd("fxlink.list")
        check("a cross-project paste makes ONE new bin in the target",
              lst["count"] == 1 and lst["links"][0]["id"] != SRC, str(lst["count"]))
        g = lst["links"][0]
        pv = [stage(bin_stage(m["host"])) for m in g["members"]]
        check("...named and set as the source's (name, stage at -6 dB), both pasted objects its members",
              g["name"] == "Src bin" and len(g["members"]) == 2
              and len(pv) == 2 and all(abs(v["gain_db"] + 6.0) < 1e-4 for v in pv), "%s %s" % (g, pv))
        ti = [next(i for i in m["instances"] if i["name"] == "Reverb")["id"] for m in g["members"]]
        cmd("plugin.set_param", plugin=ti[0], index=WET, value=0.66); idle()
        check("...and it mirrors", abs(param(ti[1], WET) - 0.66) < 1e-3, "%s" % param(ti[1], WET))
        cmd("tab.select", index=1); idle()
        src = cmd("fxlink.list")
        check("the source project keeps its own bin untouched",
              src["count"] == 1 and src["links"][0]["id"] == SRC and len(src["links"][0]["members"]) == 2)
        cmd("tab.close", index=2, discard=True); idle()

        # ── CONSOLIDATE: a bin inside is recreated as a NEW one on opening ─
        audit_clean("after the cross-project paste")
        cmd("project.new")
        cproj = os.path.join(TMP, "consol.objekat")
        K1 = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        K2 = cmd("object.add", path=BIP, lane=1, start=0)["id"]
        ke = add(K1, "4bandEq")
        KL = cmd("fxlink.create", host=K1, plugins=[ke], name="Inner")["id"]
        cmd("fxlink.attach", link=KL, host=K2)
        add_bin_stage(K1, gain_db=-9.0); idle()
        grp = cmd("group.create", ids=[K1, K2])["id"]
        cmd("project.save_as", path=cproj); idle()
        r = cmd("consolidate.make", id=grp)
        cmd("job.wait", id=r["job_id"], timeout_ms=120000); idle()
        check("consolidating leaves the timeline with an instance and no bin in sight",
              cmd("fxlink.list")["count"] == 0)
        cmd("consolidate.unmake", placement=grp); idle()
        lst = cmd("fxlink.list")
        check("unmaking gives the content back with a NEW bin (not the old id), both members",
              lst["count"] == 1 and lst["links"][0]["id"] != KL and len(lst["links"][0]["members"]) == 2, str(lst))
        kv = [stage(bin_stage(m["host"])) for m in lst["links"][0]["members"]]
        check("...its stage carried through the sidecar (-9 dB on both members)",
              len(kv) == 2 and all(abs(v["gain_db"] + 9.0) < 1e-4 for v in kv), str(kv))
        check("...and its name",  lst["links"][0]["name"] == "Inner")

        # ── the ENGINE follows: an export re-read ──────────────────────────
        audit_clean("after the consolidation")
        cmd("project.new")
        X = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        Y = cmd("object.add", path=BIP, lane=1, start=0)["id"]
        eqX = add(X, "4bandEq")
        LX = cmd("fxlink.create", host=X, plugins=[eqX])["id"]
        cmd("fxlink.attach", link=LX, host=Y)
        add_bin_stage(X)                            # neutral: the bin's level, 0 dB
        cmd("object.set_mute", ids=[Y], muted=True)
        idle()
        sX, sY = bin_stage(X), bin_stage(Y)

        def render(name):
            out = os.path.join(TMP, name)
            r = cmd("export.run", format="wav", sample_rate=44100, dithering=False,
                    start=0.0, end=0.6, path=out)
            cmd("job.wait", id=r["job_id"], timeout_ms=60000)
            return wav_peak(out)

        p0 = render("neutral.wav")
        check("the bin plays (signal through the block)", p0 > 0.05, "%s" % p0)
        cmd("plugin.set_param", plugin=sX, index=0, value=-20.0); idle()
        p1 = render("minus20.wav")
        check("the bin's volume is HEARD (-20 dB)", abs(p1 / p0 - 0.1) < 0.02, "%s / %s" % (p1, p0))
        cmd("plugin.set_param", plugin=sX, index=2, value=1); idle()
        p2 = render("muted.wav")
        check("the bin's mute is HEARD", p2 < p0 * 0.001, "%s" % p2)
        cmd("plugin.set_param", plugin=sX, index=2, value=0); idle()
        cmd("fxlink.set_enabled", link=LX, enabled=False)
        p3 = render("off.wav")
        check("a bin that is off bypasses its output stage too (level back to unity)",
              abs(p3 / p0 - 1.0) < 0.05, "%s / %s" % (p3, p0))
        cmd("fxlink.set_enabled", link=LX, enabled=True)
        p4 = render("on.wav")
        check("and back on", abs(p4 / p0 - 0.1) < 0.02, "%s / %s" % (p4, p0))

        # per member: Y is the audible one, X muted; the bin's volume follows to Y, its local one does not
        cmd("object.set_mute", ids=[Y], muted=False)
        cmd("object.set_mute", ids=[X], muted=True)
        idle()
        wait_stage(sY, -20.0, muted=False)
        py = render("member_Y.wav")
        check("the OTHER member hears the bin's volume too", abs(py / p0 - 0.1) < 0.02, "%s / %s" % (py, p0))
        cmd("fxlink.detach", host=Y, link=LX); idle()
        check("the detached member keeps its stage instance", bin_stage(Y) == sY)
        cmd("plugin.set_param", plugin=sY, index=0, value=0.0); idle()
        py2 = render("member_Y_detached.wav")
        check("a detached member plays its OWN output section (0 dB, unlike the bin's -20)",
              abs(py2 / p0 - 1.0) < 0.05, "%s / %s" % (py2, p0))
        cmd("plugin.set_param", plugin=sY, index=2, value=1); idle()
        py3 = render("member_Y_localmute.wav")
        check("...its local mute is heard", py3 < p0 * 0.001, "%s" % py3)
        cmd("fxlink.reattach", host=Y, link=LX)
        py4 = render("member_Y_reattached.wav")
        check("reattached, it plays the bin's again", abs(py4 / p0 - 0.1) < 0.02, "%s / %s" % (py4, p0))
        cmd("edit.undo")      # the reattach
        cmd("edit.undo")      # the local mute (a stage's set is an undo point)
        idle()
        py5 = render("member_Y_undone.wav")
        check("undo restores the detached member's local section in the engine (0 dB)",
              abs(py5 / p0 - 1.0) < 0.05, "%s / %s" % (py5, p0))

        # ── the SIGNAL VIEW: a bin's cards carry no link badge of their own ─────
        # (the block does). `synoptic.cards` reads what the view
        # builds from the model, so this is asserted with no screen.
        audit_clean("after the export proof")
        cmd("project.new")
        SA = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        SB = cmd("object.add", path=BIP, lane=1, start=0)["id"]
        s_eq = add(SA, "4bandEq")
        s_rev = add(SA, "reverb")
        s_solo = add(SA, "chorus")                  # outside the bin
        SL = cmd("fxlink.create", host=SA, plugins=[s_eq, s_rev], name="View")["id"]
        cmd("fxlink.attach", link=SL, host=SB); idle()

        def cards(host):
            return cmd("synoptic.cards", host=host)["cards"]

        ca = cards(SA)
        in_bin = [c for c in ca if c["in_fx_block"]]
        check("the bin's two instances are cards flagged as in the block",
              [c["name"] for c in in_bin] == ["Equalizer", "Reverb"], str(ca))
        check("...and NOT the plugin outside it", [c["in_fx_block"] for c in ca].count(False) == 1)
        check("a card in the block is an instance of the bin (linked in the model)",
              all(next(p for p in block_of(SA)["plugins"] if p["id"] == c["id"])["linked"] for c in in_bin))
        cb = cards(SB)
        check("the same holds on every member", len(cb) == 2 and all(c["in_fx_block"] for c in cb))
        check("`synoptic.cards` no longer carries a link badge or a linked emphasis (the manual link is gone)",
              all("link_badge" not in c and "linked_style" not in c for c in ca + cb))
        cmd("fxlink.detach", host=SB, link=SL); idle()
        check("a DETACHED block's cards stay in the block (its header carries the link)",
              all(c["in_fx_block"] for c in cards(SB)))
        cmd("fxlink.reattach", host=SB, link=SL); idle()

        # ── a bin that is OFF: the cards keep their own on/off, drawn GREYED ─────
        d_rev_s = defs(SL)[1]
        cmd("fxlink.set_plugin_enabled", link=SL, plugin=d_rev_s, enabled=False)      # one plugin off on its own
        check("nothing is greyed while the bin is on",
              all(not c["greyed"] for c in cards(SA)) and all(not c["greyed"] for c in cards(SB)))
        cmd("fxlink.set_enabled", link=SL, enabled=False); idle()
        grey = [c for c in cards(SA) if c["in_fx_block"]]
        check("the bin off greys every card of its block",
              len(grey) == 2 and all(c["greyed"] for c in grey), str(grey))
        check("...each keeping its OWN on/off (the on plugin on, the individually-off one off)",
              [c["enabled"] for c in grey] == [True, False], str(grey))
        check("an individually-off plugin stays tellable from an on one greyed by the bin",
              (grey[0]["enabled"], grey[0]["greyed"]) == (True, True)
              and (grey[1]["enabled"], grey[1]["greyed"]) == (False, True))
        check("...the plugin's own bypass in the model is untouched by the bin's off",
              [p["enabled"] for p in block_of(SA)["plugins"]] == [True, False])
        check("...the plugin outside the bin is not greyed",
              [c["greyed"] for c in cards(SA) if not c["in_fx_block"]] == [False])
        check("...every member is greyed", all(c["greyed"] for c in cards(SB)))
        cmd("fxlink.detach", host=SB, link=SL); idle()
        check("a block detached while the bin is off keeps the state of that moment (greyed)",
              all(c["greyed"] for c in cards(SB)))
        cmd("fxlink.set_local_output", host=SB, link=SL, enabled=True); idle()
        check("...then follows its OWN on/off, not the bin's (ungreyed while the bin stays off)",
              all(not c["greyed"] for c in cards(SB)) and all(c["greyed"] for c in cards(SA) if c["in_fx_block"]))
        cmd("fxlink.set_local_output", host=SB, link=SL, enabled=False); idle()
        check("...and is greyed by its own off", all(c["greyed"] for c in cards(SB)))
        cmd("fxlink.set_local_output", host=SB, link=SL, enabled=True)
        cmd("fxlink.reattach", host=SB, link=SL)
        cmd("fxlink.set_enabled", link=SL, enabled=True); idle()
        check("switching the bin back on ungreys the cards",
              all(not c["greyed"] for c in cards(SA)) and all(not c["greyed"] for c in cards(SB)))
        check("...and the individually-off plugin is still off",
              [c["enabled"] for c in cards(SA) if c["in_fx_block"]] == [True, False])
        cmd("fxlink.set_plugin_enabled", link=SL, plugin=d_rev_s, enabled=True); idle()

        # the single-instance manual link is gone (22 October 2026)
        check("plugin.link no longer exists", refused("plugin.link", **{"from": SA, "plugin": s_solo, "to": SB}) == "unknown_command")

        # ── the LINK OVERLAY (halo + star in the timeline, drawn while a plugin's editor is open) ─────
        # takes the BIN's colour for a plugin held by a block, and joins the hosts sharing the bin; a plain
        # plugin keeps its own colour and its own host alone.
        NCOL = 16           # ObjekatPalette.plugins
        own = next(p for p in block_of(SA)["plugins"] if p["id"] == s_eq)["color_index"]
        bin_col = (own + 1) % NCOL
        cmd("fxlink.set_color", link=SL, color_index=bin_col)
        ov = cmd("plugin.link_overlay", plugin=s_eq)
        check("the overlay of a plugin in a bin takes the BIN's colour, not the plugin's own",
              ov["color_index"] == bin_col and ov["color_index"] != own and ov["fx_link"] == SL, str(ov))
        check("...its source is the host of the plugin", ov["source"] == SA)
        check("...and it joins the other host sharing the bin", set(ov["members"]) == {SA, SB}, str(ov))
        ovb = cmd("plugin.link_overlay", plugin=inst_ids(SB)[0])
        check("seen from the other member: same colour, source is that member, same members",
              ovb["color_index"] == bin_col and ovb["source"] == SB and set(ovb["members"]) == {SA, SB}, str(ovb))
        cmd("fxlink.set_color", link=SL, color_index=(bin_col + 1) % NCOL)
        check("changing the bin's colour changes the overlay's",
              cmd("plugin.link_overlay", plugin=s_eq)["color_index"] == (bin_col + 1) % NCOL)
        cmd("fxlink.set_color", link=SL, color_index=bin_col)
        SC = cmd("object.add", path=BIP, lane=2, start=0)["id"]
        cmd("fxlink.attach", link=SL, host=SC); idle()
        check("a third member is joined by the overlay too",
              set(cmd("plugin.link_overlay", plugin=s_eq)["members"]) == {SA, SB, SC})
        cmd("fxlink.detach", host=SC, link=SL); idle()
        ovc = cmd("plugin.link_overlay", plugin=inst_ids(SC)[0])
        check("a DETACHED block's plugin stands alone (it left the group) but keeps the bin's colour",
              ovc["members"] == [SC] and ovc["color_index"] == bin_col and ovc["fx_link"] == SL, str(ovc))
        check("...and the others no longer join it", set(cmd("plugin.link_overlay", plugin=s_eq)["members"]) == {SA, SB})
        cmd("fxlink.reattach", host=SC, link=SL); idle()
        lg_src = next(p for p in chain(SA) if p["id"] == s_solo)
        ovl = cmd("plugin.link_overlay", plugin=s_solo)
        check("a plain plugin keeps its OWN colour and no bin",
              ovl["fx_link"] is None and ovl["color_index"] == lg_src["color_index"], str(ovl))
        check("...and highlights its own host alone", ovl["members"] == [SA], str(ovl))
        lone = add(SC, "chorus")
        ovn = cmd("plugin.link_overlay", plugin=lone)
        check("an unlinked plugin highlights its own host alone",
              ovn["members"] == [SC] and ovn["fx_link"] is None)
        check("an unknown plugin is refused",
              refused("plugin.link_overlay", plugin="00000000-0000-0000-0000-000000000000") == "not_found")

        # ── an EMPTY bin, born from the plugin browser's "New FX link" ───────────
        # `debug.fxlink_create_empty` is the exact function the hand calls (createEmptyFXLink). What it has
        # to prove: an empty block compiles in the engine (the signal passes), is one undo, survives a
        # save / reopen (the registry only writes the bins a block refers to — this one has its block),
        # takes a plugin afterwards, can be joined, and keeps the audit at zero.
        audit_clean("before the empty-bin phase")
        cmd("project.new")
        EA = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        EB = cmd("object.add", path=BIP, lane=1, start=0)["id"]
        e_before = add(EA, "chorus")                # a plain plugin before the bin's place
        idle()
        e_peak0 = render("empty_bin_before.wav")
        E = cmd("debug.fxlink_create_empty", host=EA, index=1); idle()
        ELID = E["id"]
        check("an empty bin is created: one bin, one member, no plugin",
              cmd("fxlink.list")["count"] == 1 and defs(ELID) == []
              and len(cmd("fxlink.get", link=ELID)["members"]) == 1)
        eb = block_of(EA)
        check("...its block sits at the asked place (after the plain plugin) and holds nothing",
              [p["id"] for p in chain(EA)][0] == e_before and chain(EA)[1].get("is_fx_block") is True
              and eb["plugins"] == [], str(chain(EA)))
        e_peak1 = render("empty_bin_after.wav")
        check("the engine compiles an empty block: the signal still passes unchanged",
              e_peak1 > 0.05 and abs(e_peak1 / e_peak0 - 1.0) < 0.02, "%s / %s" % (e_peak1, e_peak0))
        ecards = cmd("synoptic.cards", host=EA)["cards"]
        check("the signal view builds the host's cards without the empty block's (no card to draw)",
              len(ecards) == 1, str(ecards))
        audit_clean("with an empty bin")
        cmd("edit.undo"); idle()
        check("ONE undo takes the bin and its block away",
              cmd("fxlink.list")["count"] == 0 and not any(p.get("is_fx_block") for p in chain(EA)))
        cmd("edit.redo"); idle()
        check("...and redo gives them back",
              cmd("fxlink.list")["count"] == 1 and any(p.get("is_fx_block") for p in chain(EA)))
        ELID = cmd("fxlink.list")["links"][0]["id"]
        check("a bin does not hold a bin: aiming INSIDE a block is refused, nothing changes",
              refused("debug.fxlink_create_empty", host=EA, block=block_of(EA)["id"]) == "invalid_state"
              and cmd("fxlink.list")["count"] == 1)

        # saved EMPTY and reopened
        eproj = os.path.join(TMP, "empty.objekat")
        cmd("project.save_as", path=eproj); idle()
        cmd("project.new")
        check("(a fresh project holds no bin)", cmd("fxlink.list")["count"] == 0)
        cmd("project.open", path=eproj); idle()
        el = cmd("fxlink.list")
        check("the empty bin survives a save and a reopen, still empty, with its block",
              el["count"] == 1 and el["links"][0]["plugins"] == [] and len(el["links"][0]["members"]) == 1, str(el))
        ELID = el["links"][0]["id"]
        EA2 = el["links"][0]["members"][0]["host"]
        audit_clean("after reopening an empty bin")

        # filled afterwards, then joined, then undone
        r = cmd("fxlink.add_plugin", link=ELID, identifier="reverb", format="TracktionInternal"); idle()
        check("a plugin added to the empty bin lands in its block",
              len(defs(ELID)) == 1 and len(block_of(EA2)["plugins"]) == 1, str(r))
        EB2 = [o["id"] for o in cmd("object.list")["objects"] if o["id"] != EA2][0]
        cmd("fxlink.attach", link=ELID, host=EB2); idle()
        check("the other object joins it and gets an instance",
              len(block_of(EB2)["plugins"]) == 1 and len(cmd("fxlink.get", link=ELID)["members"]) == 2)
        inst_a, inst_b = block_of(EA2)["plugins"][0]["id"], block_of(EB2)["plugins"][0]["id"]
        cmd("plugin.set_param", plugin=inst_a, index=WET, value=0.63); idle()
        check("...and the two instances mirror each other", abs(param(inst_b, WET) - 0.63) < 1e-3, "%s" % param(inst_b, WET))
        cmd("edit.undo"); cmd("edit.undo"); idle()
        check("two undos empty the bin again (attach, then the plugin) and keep its block",
              defs(ELID) == [] and cmd("fxlink.list")["count"] == 1
              and block_of(EA2)["plugins"] == [] and not any(p.get("is_fx_block") for p in chain(EB2)))
        ep2 = render("empty_bin_reopened.wav")
        check("...and it still passes the signal", ep2 > 0.05, "%s" % ep2)
        audit_clean("at the end of the empty-bin phase")

        # ── NAMES (plan_synoptic_rework B.9) ────────────────────────────────
        # A bin takes the name of its object, FOLLOWS the object's renaming until the user names it by
        # hand, namesakes are numbered, several objects → the first in time, and ⌘R is contextual.
        cmd("project.new")

        def link_of(lid):
            return cmd("fxlink.get", link=lid)

        def nm(lid):
            return link_of(lid)["name"]

        def named(oid, label):
            cmd("object.rename", id=oid, name=label)
            return oid

        def two_plugins(host):
            return [add(host, "4bandEq"), add(host, "reverb")]

        K = named(cmd("object.add", path=BIP, lane=0, start=0)["id"], "Kick")
        k1 = cmd("fxlink.create", host=K, plugins=two_plugins(K))
        check("a bin made from \"Kick\" is called \"Kick\", follows it, and is not the user's",
              k1["name"] == "Kick" and k1["name_source"] == K and k1["user_named"] is False, str(k1))
        k2 = cmd("fxlink.create", host=K, plugins=two_plugins(K))
        check("a namesake is numbered: \"Kick 2\"", k2["name"] == "Kick 2" and k2["name_source"] == K, k2["name"])
        k3 = cmd("fxlink.create", host=K, plugins=two_plugins(K))
        check("...and the next \"Kick 3\"", k3["name"] == "Kick 3", k3["name"])
        K1, K2, K3 = k1["id"], k2["id"], k3["id"]

        cmd("object.rename", id=K, name="Kik"); idle()
        check("renaming the object renames its bins, through the same numbering",
              [nm(K1), nm(K2), nm(K3)] == ["Kik", "Kik 2", "Kik 3"], str([nm(K1), nm(K2), nm(K3)]))
        cmd("edit.undo"); idle()
        check("ONE undo gives back the object's name AND the bins' names",
              next(o for o in cmd("object.list")["objects"] if o["id"] == K)["name"] == "Kick"
              and [nm(K1), nm(K2), nm(K3)] == ["Kick", "Kick 2", "Kick 3"], str([nm(K1), nm(K2), nm(K3)]))
        cmd("edit.redo"); idle()
        check("...and redo renames them again", [nm(K1), nm(K2), nm(K3)] == ["Kik", "Kik 2", "Kik 3"])

        r = cmd("fxlink.rename", link=K1, name="Mine")
        check("a bin renamed by hand becomes the user's", r["name"] == "Mine" and r["user_named"] is True, str(r))
        cmd("object.rename", id=K, name="Snare"); idle()
        check("...and keeps its name when the object is renamed; the others still follow",
              [nm(K1), nm(K2), nm(K3)] == ["Mine", "Snare", "Snare 2"], str([nm(K1), nm(K2), nm(K3)]))
        cmd("object.rename", id=K, name=""); idle()
        check("clearing the object's name: the bins follow what the object is called then (its file)",
              nm(K2) == "bip.wav" and nm(K3) == "bip.wav 2" and nm(K1) == "Mine",
              str([nm(K1), nm(K2), nm(K3)]))
        cmd("object.rename", id=K, name="Kick"); idle()

        # an explicit name at creation is the user's, kept as typed, even as a namesake
        kx = cmd("fxlink.create", host=K, plugins=two_plugins(K), name="Kick")
        check("an explicit `name` is kept as typed and marked the user's",
              kx["name"] == "Kick" and kx["user_named"] is True and kx["name_source"] is None, str(kx))
        cmd("object.rename", id=K, name="Tom"); idle()
        check("...and never follows", nm(kx["id"]) == "Kick" and nm(K2) == "Tom" and nm(K3) == "Tom 2")

        # a source that goes away freezes the name; its orphan does not hold the name hostage
        Z = named(cmd("object.add", path=BIP, lane=1, start=1)["id"], "Zed")
        z1 = cmd("fxlink.create", host=Z, plugins=two_plugins(Z))["id"]
        zk = cmd("fxlink.attach", link=z1, host=K)
        cmd("object.remove", ids=[Z]); idle()
        check("a bin whose object is deleted keeps its name (still worn by K)", nm(z1) == "Zed")
        Z2 = named(cmd("object.add", path=BIP, lane=2, start=1)["id"], "Zed")
        z2 = cmd("fxlink.create", host=Z2, plugins=two_plugins(Z2))
        check("a namesake only held by a bin NOBODY uses any more does not number: \"Zed 2\"",
              z2["name"] == "Zed 2", z2["name"])      # z1 is still worn by K: it IS in use
        cmd("fxlink.release", host=K, link=z1); idle()
        z3 = cmd("fxlink.create", host=Z2, plugins=[add(Z2, "chorus"), add(Z2, "compressor")])
        check("...but once no block wears \"Zed\", the name is free again",
              z3["name"] == "Zed", z3["name"])

        # several objects: named after the FIRST in time, even when it brings no plugin of its own
        X = named(cmd("object.add", path=BIP, lane=3, start=0.2)["id"], "Xray")
        Y = named(cmd("object.add", path=BIP, lane=4, start=5)["id"], "Yank")
        two_plugins(Y)
        m = cmd("fxlink.create", objects=[Y, X])
        check("made of several objects, the bin is named after the first in time (and follows it)",
              m["name"] == "Xray" and m["name_source"] == X, str(m))
        cmd("object.rename", id=Y, name="Yoke"); idle()
        check("...not after the others", nm(m["id"]) == "Xray")
        cmd("object.rename", id=X, name="Xenon"); idle()
        check("...and follows the first", nm(m["id"]) == "Xenon")

        # a bin on a stem (a bus) is named after it, follows its renaming
        V = cmd("stem.add", name="Voice", format="stereo")["id"]
        vp = two_plugins(V)
        v = cmd("fxlink.create", host=V, plugins=vp)
        check("a bin made on a stem is named after the stem", v["name"] == "Voice" and v["name_source"] == V, str(v))
        cmd("stem.rename", id=V, name="Choir"); idle()
        check("...and follows the stem's renaming", nm(v["id"]) == "Choir")

        # an EMPTY bin laid by the browser's "New FX link"
        E = named(cmd("object.add", path=BIP, lane=5, start=0)["id"], "Echo")
        e = cmd("debug.fxlink_create_empty", host=E)
        check("an empty bin is named after its host too", e["name"] == "Echo", str(e))

        # AUTOMATIC creation: a cut / split / duplicate names the bin after the object cut
        C0 = named(cmd("object.add", path=BIP, lane=6, start=0)["id"], "Hat")
        two_plugins(C0)
        cmd("object.split_at", ids=[C0], seconds=0.3); idle()
        auto = [l for l in cmd("fxlink.list")["links"] if l["name"].startswith("Hat")]
        check("a split makes a bin named after the object cut", len(auto) == 1 and auto[0]["name"] == "Hat"
              and auto[0]["name_source"] == C0 and auto[0]["user_named"] is False, str(auto))
        cmd("object.rename", id=C0, name="Ride"); idle()
        check("...which follows the ORIGINAL's renaming", nm(auto[0]["id"]) == "Ride")

        # AN OBJECT WITHOUT A LABEL: the bin takes the name the object DISPLAYS (its file's name), never
        # "FX link N", and still follows the object (`name_source`). The group is the case that used to fail:
        # a cut group is taken out of the model before its plugins are copied, so the name was looked up
        # on an object that was no longer there.
        def display_name(oid):
            return [o for o in cmd("object.list")["objects"] if o["id"] == oid][0]["name"]

        def bin_hosting(oid):
            return [l for l in cmd("fxlink.list")["links"] if any(m["host"] == oid for m in l["members"])]

        U = cmd("object.add", path=BIP, lane=8, start=0)["id"]
        two_plugins(U)
        cmd("object.split_at", ids=[U], seconds=0.3); idle()
        ub = bin_hosting(U)
        check("a split of an UNLABELLED clip names the bin after its displayed name (the file's)",
              len(ub) == 1 and ub[0]["name"].startswith(display_name(U)) and not ub[0]["name"].startswith("FX link")
              and ub[0]["name_source"] == U and ub[0]["user_named"] is False, str(ub))

        UA = cmd("object.add", path=BIP, lane=9, start=0)["id"]
        UB = cmd("object.add", path=BIP, lane=10, start=0)["id"]
        UG = cmd("group.create", ids=[UA, UB])["id"]
        two_plugins(UG)
        group_name = display_name(UG)
        cmd("object.split_at", ids=[UG], seconds=0.3, window_only=True); idle()      # the scissors tool's cut
        gb = bin_hosting(UG)
        check("the scissors on an UNLABELLED group name the bin after the group's displayed name",
              len(gb) == 1 and gb[0]["name"].startswith(group_name) and not gb[0]["name"].startswith("FX link")
              and gb[0]["name_source"] == UG and gb[0]["user_named"] is False, "%s | %s" % (group_name, gb))
        cmd("object.rename", id=UG, name="Pad"); idle()
        check("...and that bin follows the group's renaming", nm(gb[0]["id"]) == "Pad")

        UH = cmd("object.add", path=BIP, lane=11, start=0)["id"]
        UI = cmd("object.add", path=BIP, lane=12, start=0)["id"]
        UJ = cmd("group.create", ids=[UH, UI])["id"]
        two_plugins(UJ)
        cmd("object.split_at", ids=[UJ], seconds=0.3); idle()                           # the deep cut
        jb = bin_hosting(UJ)
        check("the deep cut of an unlabelled group names its bin the same way",
              len(jb) == 1 and not jb[0]["name"].startswith("FX link") and jb[0]["name_source"] == UJ, str(jb))
        D0 = named(cmd("object.add", path=BIP, lane=7, start=0)["id"], "Ride")
        two_plugins(D0)
        cmd("object.duplicate", ids=[D0]); idle()
        names = sorted(l["name"] for l in cmd("fxlink.list")["links"] if l["name"].startswith("Ride"))
        check("a duplicate makes a bin named after the original, numbered against the namesake",
              names == ["Ride", "Ride 2"], str(names))
        # paste
        cmd("selection.set", ids=[D0]); cmd("clipboard.copy"); cmd("clipboard.paste"); idle()
        check("a paste does not add a bin for an already-linked original",
              len([l for l in cmd("fxlink.list")["links"] if l["name"].startswith("Ride")]) == 2)
        audit_clean("after the names phase")

        # save / reopen: the names, the flag and the source survive; the follow still works
        before = {l["id"]: (l["name"], l["user_named"], l["name_source"]) for l in cmd("fxlink.list")["links"]}
        nproj = os.path.join(TMP, "names.objekat")
        cmd("project.save_as", path=nproj); idle()
        cmd("project.new")
        cmd("project.open", path=nproj); idle()
        after = {l["id"]: (l["name"], l["user_named"], l["name_source"]) for l in cmd("fxlink.list")["links"]}
        check("names, `user_named` and `name_source` survive a save and a reopen",
              after == before, "%s\n%s" % (sorted(before.items()), sorted(after.items())))
        cmd("object.rename", id=K, name="Floor"); idle()
        check("...and a reopened bin still follows its object",
              cmd("fxlink.get", link=K2)["name"] == "Floor" and cmd("fxlink.get", link=K1)["name"] == "Mine")

        # ⌘R, contextual: the signal view's selection on ONE bin renames the bin; else as before
        def shortcut():
            return cmd("debug.rename_shortcut")

        cmd("plugin.deselect"); cmd("selection.set", ids=[K])
        r = shortcut()
        check("⌘R with the timeline's keyboard renames the selected object (as before)",
              r["target"] == "object" and r["id"] == K and r["renaming_fxlink"] is None, str(r))
        blk_k2 = next(p for p in cmd("plugin.list", host=K)["plugins"] if p.get("is_fx_block") and p.get("link") == K2)
        cards2 = [q["id"] for q in blk_k2["plugins"]]
        cmd("plugin.select", host=K, plugins=[cards2[0]])
        r = shortcut()
        check("⌘R with ONE card of a bin selected opens that bin's rename field",
              r["target"] == "fxlink" and r["id"] == K2 and r["renaming_fxlink"] == K2, str(r))
        cmd("plugin.select", host=K, plugins=cards2)
        r = shortcut()
        check("...and with every card of the bin selected", r["target"] == "fxlink" and r["id"] == K2, str(r))
        blk_k3 = next(p for p in cmd("plugin.list", host=K)["plugins"] if p.get("is_fx_block") and p.get("link") == K3)
        cmd("plugin.select", host=K, plugins=[cards2[0], blk_k3["plugins"][0]["id"]])
        r = shortcut()
        check("...but not with cards of TWO bins: back to the object", r["target"] == "object" and r["renaming_fxlink"] is None, str(r))
        cmd("plugin.select", host=K, plugins=[])
        r = shortcut()
        check("...nor with the view holding the keyboard on nothing: back to the object",
              r["target"] == "object" and r["id"] == K, str(r))
        cmd("plugin.deselect"); cmd("selection.clear")
        check("...and with nothing selected anywhere, nothing", shortcut()["target"] == "none")

        # the typed name commits through the same door as `fxlink.rename`
        cmd("fxlink.rename", link=K2, name="Typed"); idle()
        check("the field's commit marks the name as the user's", cmd("fxlink.get", link=K2)["user_named"] is True)

        audit_clean("at the end of the scenario (signal view, overlay)")

        # ── a chain that BRANCHES goes into its bin WHOLE (format 50) ─────
        # A cut of an object whose chain holds a parallel block links the whole chain — the plain plugins
        # AND the parallel block with what its branches hold — as ONE bin, as it does for a series chain.
        cmd("project.new")
        P = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        eqA = add(P, "4bandEq"); rvP = add(P, "reverb"); eqB = add(P, "4bandEq")
        made = cmd("plugin.branch", host=P, plugin=rvP)
        RK = made["block"]
        check("parallel: the reverb is put in parallel (a block of two branches)",
              RK is not None and [p["id"] for p in chain(P)] == [eqA, RK, eqB], str(made))
        st0 = cmd("plugin.add_gain_stage", host=P, face="gain", series={"voice": RK, "index": 1}, gain_db=-4)
        cmd("plugin.set_voice", host=P, block=RK, voice=0, gain_db=-3.0)
        check("parallel: no bin before the cut", cmd("fxlink.list")["count"] == 0)

        def rack_in_block(host):
            return next(p for p in block_of(host)["plugins"] if p.get("is_rack"))

        cmd("object.split_at", ids=[P], seconds=0.3); idle()
        objs = all_objects()
        lst = cmd("fxlink.list")
        check("parallel: a cut makes ONE bin for the whole chain", lst["count"] == 1, str(lst))
        PL = lst["links"][0]["id"]
        check("parallel: both halves are members, attached",
              len(lst["links"][0]["members"]) == 2 and not any(m["detached"] for m in lst["links"][0]["members"]))
        check("parallel: each half holds the block ALONE (nothing left beside it)",
              len(objs) == 2 and all(len(chain(h)) == 1 and chain(h)[0].get("is_fx_block") for h in objs),
              str([chain(h) for h in objs]))
        P1, P2 = (P, [o for o in objs if o != P][0])
        dl = cmd("fxlink.get", link=PL)["plugins"]
        check("parallel: the DEFINITION has the chain's shape: EQ, a parallel block, EQ",
              len(dl) == 3 and dl[1].get("is_rack") and not dl[0].get("is_rack") and not dl[2].get("is_rack")
              and [len(v) for v in dl[1]["voices"]] == [1, 1], str(dl))
        check("parallel: ...the branch gains travel into the definition",
              abs(dl[1]["wet_db"][0] + 3.0) < 1e-3, str(dl[1].get("wet_db")))
        r1, r2 = rack_in_block(P1), rack_in_block(P2)
        check("parallel: the ORIGINAL keeps its own instances (same ids: nothing reloaded)",
              [p["id"] for p in block_of(P1)["plugins"]] == [eqA, RK, eqB]
              and r1["voices"][0][0]["id"] == rvP, str(block_of(P1)))
        check("parallel: every instance names its definition, the parallel block included",
              r1.get("definition") == dl[1]["id"] and r2.get("definition") == dl[1]["id"]
              and r1["voices"][0][0]["linked"] and r2["voices"][1][0]["linked"])
        ids1 = {r1["id"], r1["voices"][0][0]["id"], r1["voices"][1][0]["id"]}
        ids2 = {r2["id"], r2["voices"][0][0]["id"], r2["voices"][1][0]["id"]}
        check("parallel: the copy's instances have ids of their own", not ids1 & ids2, "%s %s" % (ids1, ids2))
        audit_clean("after the cut of a parallel chain")
        rv1, rv2 = r1["voices"][0][0]["id"], r2["voices"][0][0]["id"]
        cmd("plugin.set_param", plugin=rv1, index=WET, value=0.61); idle()
        check("parallel: a plugin in a BRANCH mirrors its sibling", abs(param(rv2, WET) - 0.61) < 1e-3,
              "%s" % param(rv2, WET))

        # the branch gestures are gestures on the DEFINITION
        cmd("plugin.set_voice", host=P1, block=r1["id"], voice=1, gain_db=-6.0); idle()
        check("parallel: a branch gain set on one member reaches the other and the definition",
              abs(rack_in_block(P2)["wet_db"][1] + 6.0) < 1e-3
              and abs(cmd("fxlink.get", link=PL)["plugins"][1]["wet_db"][1] + 6.0) < 1e-3,
              str(rack_in_block(P2)["wet_db"]))
        cmd("plugin.set_voice", host=P2, block=r2["id"], voice=0, muted=True); idle()
        check("parallel: a branch mute too", rack_in_block(P1)["voice_mutes"] == [True, False],
              str(rack_in_block(P1)["voice_mutes"]))
        cmd("edit.undo"); idle()
        check("parallel: ...and ONE undo takes it back on both", rack_in_block(P1)["voice_mutes"] == [False, False]
              and rack_in_block(P2)["voice_mutes"] == [False, False])
        cmd("plugin.toggle", host=P1, plugin=rv1); idle()
        check("parallel: bypassing a plugin of a branch bypasses it on every member",
              rack_in_block(P2)["voices"][0][0]["enabled"] is False)
        cmd("plugin.toggle", host=P1, plugin=rv1); idle()
        g = cmd("plugin.add_gain_stage", host=P1, face="gain", series={"voice": r1["id"], "index": 0}, index=1, gain_db=2)
        idle()
        check("parallel: a stage laid in a branch of the bin joins the definition: both members get one",
              len(rack_in_block(P1)["voices"][0]) == 2 and len(rack_in_block(P2)["voices"][0]) == 2,
              str(rack_in_block(P2)["voices"]))
        new2 = rack_in_block(P2)["voices"][0][1]["id"]
        cmd("plugin.remove", host=P2, plugin=new2); idle()
        check("parallel: removing it from the other member removes it from both",
              len(rack_in_block(P1)["voices"][0]) == 1 and len(rack_in_block(P2)["voices"][0]) == 1)
        # ── the structure of a bin's branches is the DEFINITION's too: branching, dragging, a cable's choice ──
        def shape(host):
            """The bin's block of `host` as nested lists of identifiers ('//' for a parallel block)."""
            def walk(series):
                out = []
                for e in series:
                    if e.get("is_rack"):
                        out.append([walk(v) for v in e["voices"]])
                    elif e.get("channel_pick") or e.get("is_channel_pick"):
                        continue
                    else:
                        out.append(e.get("identifier") or e.get("name"))
                return out
            return walk(block_of(host)["plugins"])

        def same_shape(label, expect):
            a, b = shape(P1), shape(P2)
            check(label, a == expect and b == expect, "P1=%s P2=%s" % (a, b))

        cmd("plugin.deselect")
        base = shape(P1)
        check("parallel: (start of the branch gestures) both members alike", shape(P2) == base, str(base))
        rk1 = rack_in_block(P1)["id"]
        rv1 = rack_in_block(P1)["voices"][0][0]["id"]
        eq1 = [p for p in block_of(P1)["plugins"] if not p.get("is_rack")]

        made = cmd("plugin.branch", host=P1, plugin=rv1); idle()
        same_shape("parallel: a branch made in a bin's branch is made on EVERY member",
                   ["4bandEq", [[[["reverb"], []]], ["objGainStage"]], "4bandEq"])
        check("parallel: ...the member's own reverb is kept (same id)",
              rv1 in [x["id"] for x in made["branched"]] if isinstance(made["branched"][0], dict) else rv1 in made["branched"],
              str(made.get("branched")))
        cmd("edit.undo"); idle()
        same_shape("parallel: ...one undo takes it back on both", base)

        cmd("plugin.branch", host=P1, plugin=eq1[0]["id"]); idle()
        same_shape("parallel: a branch made at the ROOT of a bin goes into the definition too",
                   [[["4bandEq"], []], [["reverb"], ["objGainStage"]], "4bandEq"])
        cmd("edit.undo"); idle()
        same_shape("parallel: ...undone on both", base)

        r = cmd("plugin.drop_at", **{"from": P1}, plugin=rv1, host=P1, series={"voice": rk1, "index": 1}, at=0); idle()
        same_shape("parallel: a card dragged from one branch of the bin to another moves on EVERY member",
                   ["4bandEq", [[], ["reverb", "objGainStage"]], "4bandEq"])
        check("parallel: ...the drag answers a move and keeps the instance",
              r["outcome"] == "move" and r["placed"] and rv1 in [e["id"] for e in rack_in_block(P1)["voices"][1]], str(r))
        cmd("edit.undo"); idle()
        same_shape("parallel: ...undone on both", base)

        cmd("plugin.drop_at", **{"from": P1}, plugin=eq1[1]["id"], host=P1, series={"voice": rk1, "index": 1}, at=0); idle()
        same_shape("parallel: a card of the bin's root dragged INTO one of its branches moves on every member",
                   ["4bandEq", [["reverb"], ["4bandEq", "objGainStage"]]])
        cmd("edit.undo"); idle()
        same_shape("parallel: ...undone on both", base)

        r = cmd("plugin.drop_at", **{"from": P1}, plugin=eq1[0]["id"], host=P1, series={"voice": rk1, "index": 0},
                at=1, mode="copy"); idle()
        same_shape("parallel: a ⌥-copy dropped into a bin's branch lands on every member",
                   ["4bandEq", [["reverb", "4bandEq"], ["objGainStage"]], "4bandEq"])
        check("parallel: ...as a copy into the bin", r["outcome"] == "copy_into_bin", str(r))
        cmd("edit.undo"); idle()
        same_shape("parallel: ...undone on both", base)

        plain = add(P1, "reverb")
        r = cmd("plugin.drop_at", **{"from": P1}, plugin=plain, host=P1, series={"voice": rk1, "index": 1}, at=1); idle()
        same_shape("parallel: a PLAIN plugin dropped into a bin's branch joins the bin (every member)",
                   ["4bandEq", [["reverb"], ["objGainStage", "reverb"]], "4bandEq"])
        check("parallel: ...it left its place outside the bin, its id kept",
              r["outcome"] == "adopt_into_bin" and not any(p["id"] == plain for p in chain(P1) if not p.get("is_fx_block"))
              and plain in [e["id"] for e in rack_in_block(P1)["voices"][1]], str(r))
        cmd("edit.undo"); idle()
        cmd("edit.undo"); idle()
        same_shape("parallel: ...undone (and the plain plugin's add too)", base)

        r = cmd("plugin.drop_at", **{"from": P1}, plugin=rv1, host=P1, series="root", at=0); idle()
        check("parallel: a card dragged OUT of a bin's branch leaves the bin: plain on this host, gone from the other",
              r["outcome"] == "extract_from_bin" and chain(P1)[0]["id"] == rv1
              and rack_in_block(P2)["voices"][0] == [], str(r))
        cmd("edit.undo"); idle()
        same_shape("parallel: ...undone on both", base)

        # a cable's channel choice in a branch of a bin (a stereo source, so that the cable has a choice)
        import struct, wave
        st = os.path.join(TMP, "stereo_par.wav")
        with wave.open(st, "wb") as w:
            w.setnchannels(2); w.setsampwidth(2); w.setframerate(22050)
            w.writeframes(b"".join(struct.pack("<hh", 3000, -3000) for _ in range(22050)))
        S = cmd("object.add", path=st, lane=4, start=0)["id"]
        add(S, "4bandEq"); rs = add(S, "reverb")
        RS = cmd("plugin.branch", host=S, plugin=rs)["block"]
        cmd("plugin.add_gain_stage", host=S, face="gain", series={"voice": RS, "index": 1}, gain_db=0)
        cmd("object.split_at", ids=[S], seconds=0.5); idle()
        S2 = [o for o in all_objects() if o not in (P1, P2, S)][0]
        rS1, rS2 = rack_in_block(S)["id"], rack_in_block(S2)["id"]
        rows = [c for c in cmd("chain.cables", host=S)["cables"] if c["series"] == "voice-%s-1" % rS1]
        offered = rows[0]["offered"] if rows else []
        check("parallel: a cable in a bin's branch offers a choice (stereo source)", "left" in offered, str(rows))
        if "left" in offered:
            r = cmd("chain.set_cable", host=S, series="voice-%s-1" % rS1, index=0, choice="left"); idle()
            row2 = [c for c in cmd("chain.cables", host=S2)["cables"] if c["series"] == "voice-%s-1" % rS2]
            check("parallel: a channel choice written in a bin's branch reaches every member",
                  r["changed"] and r["instances"] == 2 and row2 and row2[0]["choice"] == "left", "%s %s" % (r, row2))
            cmd("edit.undo"); idle()
            row2 = [c for c in cmd("chain.cables", host=S2)["cables"] if c["series"] == "voice-%s-1" % rS2]
            check("parallel: ...one undo takes it away on both", row2 and row2[0]["choice"] == "stereo", str(row2))
        audit_clean("after the structure gestures in a bin's branches")

        # a parallel block whose branch carries a channel CHOICE goes into the bin with it, at the cut
        T = cmd("object.add", path=st, lane=6, start=0)["id"]
        add(T, "4bandEq"); rt = add(T, "reverb")
        RT = cmd("plugin.branch", host=T, plugin=rt)["block"]
        cmd("plugin.add_gain_stage", host=T, face="gain", series={"voice": RT, "index": 1}, gain_db=0)
        r = cmd("chain.set_cable", host=T, series="voice-%s-1" % RT, index=0, choice="left"); idle()
        check("parallel: (a choice written in a plain branch)", r["changed"], str(r))
        nb = cmd("fxlink.list")["count"]
        cmd("object.split_at", ids=[T], seconds=0.5); idle()
        T2 = [o for o in all_objects() if o not in (P1, P2, S, S2, T)][0]
        check("parallel: a branch with a channel choice no longer keeps the block out of the bin: ONE new bin",
              cmd("fxlink.list")["count"] == nb + 1 and len(chain(T)) == 1 and chain(T)[0].get("is_fx_block")
              and len(chain(T2)) == 1 and chain(T2)[0].get("is_fx_block"), "%s | %s" % (chain(T), chain(T2)))
        rT1, rT2 = rack_in_block(T)["id"], rack_in_block(T2)["id"]
        c1 = [c for c in cmd("chain.cables", host=T)["cables"] if c["series"] == "voice-%s-1" % rT1]
        c2 = [c for c in cmd("chain.cables", host=T2)["cables"] if c["series"] == "voice-%s-1" % rT2]
        check("parallel: ...the choice is kept on the original and carried by the copy",
              c1 and c1[0]["choice"] == "left" and c2 and c2[0]["choice"] == "left"
              and c1[0]["pick"] != c2[0]["pick"], "%s | %s" % (c1, c2))
        check("parallel: ...and the engine holds it on both", c1 and c1[0].get("engine_mode") == "left"
              and c2 and c2[0].get("engine_mode") == "left", "%s | %s" % (c1, c2))
        tl = next(l for l in cmd("fxlink.list")["links"] if any(m["host"] == T for m in l["members"]))
        dv = cmd("fxlink.get", link=tl["id"])["plugins"][1]["voices"][1]
        check("parallel: ...the choice is the definition's", any(e.get("channel_pick") for e in dv), str(dv))
        cmd("chain.set_cable", host=T2, series="voice-%s-1" % rT2, index=0, choice="right"); idle()
        c1 = [c for c in cmd("chain.cables", host=T)["cables"] if c["series"] == "voice-%s-1" % rT1]
        check("parallel: ...changed on the copy, the original follows", c1 and c1[0]["choice"] == "right", str(c1))
        audit_clean("after a cut of a branch carrying a channel choice")
        cmd("fxlink.delete", link=tl["id"])
        cmd("object.remove", ids=[T, T2]); idle()

        for l in cmd("fxlink.list")["links"]:
            if any(m["host"] in (S, S2) for m in l["members"]):
                cmd("fxlink.delete", link=l["id"])
        cmd("object.remove", ids=[S, S2]); idle()
        check("parallel: (the stereo fixture gone) one bin left", cmd("fxlink.list")["count"] == 1)
        cmd("plugin.set_voice", host=P1, block=r1["id"], voice=1, remove=True); idle()
        check("parallel: removing a branch inlines the block on EVERY member (instances kept)",
              [p["id"] for p in block_of(P1)["plugins"] if not p.get("gain_stage")] == [eqA, rvP, eqB]
              and not any(p.get("is_rack") for p in block_of(P2)["plugins"])
              and len(block_of(P2)["plugins"]) == 4, str(block_of(P2)["plugins"]))
        kept = [block_of(h)["plugins"][2] for h in (P1, P2)]
        check("parallel: ...and the last branch's -3 dB stays, as a stage of the bin (M-PLG-13)",
              all(p.get("gain_stage") == "gain" and p["linked"]
                  and abs(cmd("plugin.gain_stage", plugin=p["id"])["gain_db"] + 3) < 1e-3 for p in kept), str(kept))
        cmd("edit.undo"); idle()
        check("parallel: ...one undo brings the parallel block back on both",
              any(p.get("is_rack") for p in block_of(P1)["plugins"])
              and any(p.get("is_rack") for p in block_of(P2)["plugins"]))
        audit_clean("after the branch gestures in a bin")

        # detached, then reattached: realigned on the bin, branches included
        cmd("fxlink.detach", host=P2, link=PL); idle()
        cmd("plugin.set_voice", host=P1, block=rack_in_block(P1)["id"], voice=0, gain_db=-9.0); idle()
        check("parallel: a DETACHED member no longer follows a branch gain",
              abs(rack_in_block(P2)["wet_db"][0] + 9.0) > 1e-3, str(rack_in_block(P2)["wet_db"]))
        cmd("fxlink.reattach", host=P2, link=PL); idle()
        check("parallel: reattached, it realigns on the bin's branch gain",
              abs(rack_in_block(P2)["wet_db"][0] + 9.0) < 1e-3, str(rack_in_block(P2)["wet_db"]))

        # save / reopen
        projP = os.path.join(TMP, "parallel.objekat")
        cmd("project.save_as", path=projP); idle()
        cmd("project.new")
        cmd("project.open", path=projP); idle()
        lst = cmd("fxlink.list")
        dl = cmd("fxlink.get", link=PL)["plugins"] if lst["count"] == 1 else []
        check("parallel: the bin survives a save and a reopen, its parallel block included",
              lst["count"] == 1 and len(lst["links"][0]["members"]) == 2 and len(dl) == 3 and dl[1].get("is_rack"),
              str(lst))
        r1, r2 = rack_in_block(P1), rack_in_block(P2)
        cmd("plugin.set_param", plugin=r2["voices"][0][0]["id"], index=WET, value=0.33); idle()
        check("parallel: ...and the branch still mirrors after the reopen",
              abs(param(r1["voices"][0][0]["id"], WET) - 0.33) < 1e-3)

        # a second cut of a member: the copy joins the same bin, its parallel block with fresh ids
        o2 = next(o for o in cmd("object.list")["objects"] if o["id"] == P2)
        st2 = o2.get("start", o2.get("start_time", 0.3)); du2 = o2.get("duration", 0.2)
        cmd("object.split_at", ids=[P2], seconds=st2 + du2 / 2); idle()
        lst = cmd("fxlink.list")
        check("parallel: cutting a member again adds a third member to the SAME bin",
              lst["count"] == 1 and len(lst["links"][0]["members"]) == 3, str(lst))
        audit_clean("after a second cut of a parallel bin's member")

        # the split, undone, gives the plain chain back (the parallel block still a plain one)
        cmd("project.new")
        Q = cmd("object.add", path=BIP, lane=0, start=0)["id"]
        add(Q, "4bandEq"); rq = add(Q, "reverb")
        RQ = cmd("plugin.branch", host=Q, plugin=rq)["block"]
        cmd("object.split_at", ids=[Q], seconds=0.3); idle()
        cmd("edit.undo"); idle()
        check("parallel: ONE undo takes the cut, the bin and the block away (the parallel block plain again)",
              cmd("fxlink.list")["count"] == 0 and len(all_objects()) == 1
              and [p["id"] for p in chain(Q)][1] == RQ and chain(Q)[1].get("is_rack")
              and not chain(Q)[1].get("definition"), str(chain(Q)))

        # the explicit creation from objects takes the parallel block as well
        Q2 = cmd("object.add", path=BIP, lane=2, start=0)["id"]
        made = cmd("fxlink.create", objects=[Q, Q2])
        dl = cmd("fxlink.get", link=made["id"])["plugins"] if made.get("id") else []
        check("parallel: « create an FX link » from objects takes the whole chain, the parallel block included",
              len(dl) == 2 and dl[1].get("is_rack"), str(made))
        audit_clean("at the end of the parallel phase")

finally:
    shutil.rmtree(TMP, ignore_errors=True)

print()
print("%d assertion(s), %d failure(s)" % (total, len(fails)))
if fails:
    for f in fails:
        print("  FAILED: " + f)
    sys.exit(1)
print("ALL PASS")
