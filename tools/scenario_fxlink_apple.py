#!/usr/bin/env python3
"""FX link, an external plugin every Mac has: members agree live, in the file, after an undo, and a divergence is seen and repaired.

    objekat.app/Contents/MacOS/objekat --headless --api --no-audio --no-recent --socket=/tmp/o.sock
    ./scenario_fxlink_apple.py /tmp/o.sock /tmp/trial/project.objekat [--external=aufx,lpas,appl]

Exit: 0 if every assertion passes, 1 otherwise.
"""
import json, os, sys
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE)
from objekat_cli import ObjekatClient

if len(sys.argv) < 3: print(__doc__); sys.exit(2)
SOCK, PROJ = sys.argv[1:3]; AU = next((a.split("=", 1)[1] for a in sys.argv[3:] if a.startswith("--external=")), "aufx,lpas,appl")
c = ObjekatClient(SOCK, timeout=60).connect(); faux = []


def cmd(nom, **p): return c.send(nom, p)


def check(quoi, ok, detail=""):
    print(("ok    " if ok else "FAIL  ") + quoi + ("" if ok else "   %s" % (detail,)))
    if not ok: faux.append(quoi)


def idle():
    cmd("wait_idle", timeout_ms=30000)


def lien(): return cmd("fxlink.list")["links"][0]
def instances(): return [m["instances"][0]["id"] for m in lien()["members"]]
def etat(p): return cmd("plugin.get_state", plugin=p)["state"]
def pareils(l): return len({etat(p) for p in l}) == 1


bip = HERE + "/fixtures/bip.wav"; cmd("project.new"); a, b, d = (cmd("object.add", path=bip, lane=i)["id"] for i in range(3))
p = cmd("plugin.add", host=a, identifier=AU)["plugin"]["id"]; idle()
i = next(x["index"] for x in cmd("plugin.get_params", plugin=p)["params"] if x.get("param_id") not in ("dry level", "wet level"))
regler = lambda q, v: cmd("plugin.set_param", plugin=q, index=i, value=v); lire = lambda q: cmd("plugin.get_params", plugin=q)["params"][i]["value"]
regler(p, .3); k = cmd("fxlink.create", host=a, plugins=[p])["id"]; cmd("fxlink.attach", link=k, host=b); idle()
l = instances(); check("the first member keeps its instance, the second is born with its settings", l[0] == p and pareils(l), l)
regler(l[1], .6); check("a setting on one member is heard on the other", abs(lire(l[0]) - lire(l[1])) < 1e-6 and abs(lire(l[0]) - .6) < 1e-3, [lire(q) for q in l])
cmd("object.move", id=d, start=1.0); regler(l[0], .9); cmd("edit.undo"); idle()
check("an undo of something else gives the setting of that moment back to both", all(abs(lire(q) - .6) < 1e-3 for q in l), [lire(q) for q in l])
cmd("fxlink.detach", host=b, link=k); regler(l[0], .2); check("a detached member stays as it was", abs(lire(l[1]) - .6) < 1e-3, lire(l[1]))
cmd("fxlink.reattach", host=b, link=k); idle(); l = instances(); check("back, it takes the bin's settings", pareils(l) and abs(lire(l[1]) - .2) < 1e-3, [lire(q) for q in l])
cmd("fxlink.attach", link=k, host=d); idle(); l = instances(); cmd("project.save_as", path=PROJ); idle(); check("nothing to repair", cmd("fxlink.divergences")["count"] == 0)
bon = etat(l[0]); regler(l[0], .8); autre = etat(l[0]); regler(l[0], .2); cmd("project.save"); idle(); cmd("debug.plugin_inject_state", plugin=l[2], state=autre)
v = cmd("fxlink.divergences"); check("a member that drifted is seen", v["count"] == 1 and v["divergences"][0]["divergent_count"] == 1, v)
cmd("project.save"); idle(); cmd("project.open", path=PROJ); idle()
v = cmd("project.load_status")["last_load"]; check("...and said when the file is opened", v["fx_link_divergence_count"] == 1 and "1 of 3 members" in (v["fx_link_divergence_report"] or ""), v)
l = instances(); v = cmd("fxlink.repair_divergences"); idle(); check("one repair, and all play the definition", v["instances"] == [l[2]] and pareils(l), v)
cmd("edit.undo"); idle(); check("...that one undo takes back", cmd("fxlink.divergences")["count"] == 1)
v = cmd("fxlink.sync", plugin=l[0]); check("fxlink.sync lays one member's state on the others", v["pushed"] == [l[2]] and pareils(l), v)
cmd("project.save"); idle(); f = json.load(open(PROJ)); defs = {x["plugins"][0]["stateXML"].split('state="')[1].split('"')[0] for x in f["fxLinks"]}
membres = {x["fxBlock"]["plugins"][0]["stateXML"].split('state="')[1].split('"')[0] for o in f["items"] for x in o["plugins"]}
check("the file holds one state, the definition's included", defs == membres and len(defs) == 1, (len(defs), len(membres)))
# Le dosage d'un plugin s'écrit dans son état : réglé en dernier, il ne fait pas oublier ce qui le précède.
n = cmd("plugin.add", host=d, identifier=AU)["plugin"]["id"]; idle(); ps = cmd("plugin.get_params", plugin=n)["params"]; sec = next(x["index"] for x in ps if x.get("param_id") == "dry level")
cmd("plugin.set_param", plugin=n, index=i, value=.7); cmd("plugin.set_param", plugin=n, index=sec, value=.4); e = cmd("object.add", path=bip, lane=5)["id"]; cmd("plugin.copy", **{"from": d, "to": e, "plugins": [n]}); idle()
q = cmd("plugin.list", host=e)["plugins"][0]["id"]; v = [cmd("plugin.get_params", plugin=q)["params"][x]["value"] for x in (i, sec)]; check("a copy has the setting and the dry level that came after it", abs(v[0] - .7) < 1e-3 and abs(v[1] - .4) < 1e-3, v)
print("%d FAILED" % len(faux) if faux else "ALL PASS"); sys.exit(bool(faux))
