#!/usr/bin/env python3
"""Les deux apps devant les mêmes gestes sur des chaînes de plugins : mêmes réponses, même projet après chacun (docs/portage/lot-4.md, étapes C à E).

    memes_chaines.py APP_SWIFT APP_RUST [TIRAGES] [PREMIER]

Sur Mac, sans fenêtre ni vraie carte. Effets d'Objekat, un effet mono et deux instruments d'Apple. Chaque tirage part d'un projet neuf et fait des gestes au hasard, choisis dans ce
que l'app Swift montre ; un identifiant tiré par l'une est celui que l'autre a tiré au même endroit. TRACE=1 : dit chaque geste.
"""
import json, os, random, re, sys
import aller_retour
from aller_retour import App, diff
UUID = re.compile(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}")
ICI = os.path.dirname(os.path.abspath(__file__)); SON = os.path.normpath(ICI + "/../fixtures/bip.wav"); TRACE = os.environ.get("TRACE")
EFFETS = ["4bandEq", "reverb", "delay", "compressor", "chorus", "lowpass"]; INSTRUMENTS = ["aumu,dls ,appl", "aumu,samp,appl"]; ATTEND = ("debug.engine_chain", "debug.chain_audit", "debug.plugin_buses", "plugin.latency", "stem.latency", "plugin.channel_layouts", "plugin.set_channel_layout"); MONO = "aufx,lpas,appl"; LIENS, CANAUX = float(os.environ.get("LIENS", ".4")), float(os.environ.get("CANAUX", ".4")); INTRUS = "000000EE-0000-4000-8000-0000000000EE"


class Deux:
    """Les deux apps, et qui est qui."""
    def __init__(self, swift, rust): self.apps = swift, rust; self.vers = {}; self.retour = {}

    def marier(self, a, b, at, d):
        if isinstance(a, dict) and isinstance(b, dict):
            for k in a.keys() & b.keys(): self.marier(a[k], b[k], at + "/" + k, d)
        elif isinstance(a, list) and isinstance(b, list) and len(a) == len(b):
            for i, (x, y) in enumerate(zip(a, b)): self.marier(x, y, "%s/%d" % (at, i), d)
        elif isinstance(a, str) and isinstance(b, str) and "stateXML" not in at:
            x, y = UUID.findall(a), UUID.findall(b)
            if len(x) == len(y):
                for p, q in zip(x, y):
                    if self.vers.setdefault(p, q) != q or self.retour.setdefault(q, p) != p: d.append("%s: pas le même (%s | %s)" % (at, p, q))

    def traduire(self, x): return json.loads(UUID.sub(lambda m: self.vers.get(m[0], m[0]), json.dumps(x)))

    def neutre(self, x):
        def sans(v):
            if isinstance(v, dict): return {k: sans(w) for k, w in v.items() if k not in ("colorIndex", "color_index", "sourceFile", "instance", "path", "filePath", "modified", "name_source") and not (k == "stateXML" and isinstance(w, str) and re.search(r'<PLUGIN type="\w+"/>\s*$', w))}
            if isinstance(v, str) and "<PLUGIN" in v: return re.sub(r'muted="([0-9.]+)"', lambda m: 'muted="%d"' % (float(m[1]) >= .5), re.sub(r'"(-?[0-9.]+(?:e-?[0-9]+)?)"', lambda m: '"%.5g"' % float(m[1]), re.sub(r"\s+", " ", v)))     # le même nombre, écrit autrement
            return [sans(w) for w in v] if isinstance(v, list) else v
        return sans(x)

    def faire(self, cmd, **p):
        """Rend la réponse de l'app Swift, et ce qui diffère. Rien si son projet vient de se casser, pas l'autre."""
        if cmd in ATTEND: [x.ask("wait_idle", timeout_ms=5000) for x in self.apps]
        a, b = self.apps[0].ask(cmd, **p), self.apps[1].ask(cmd, **self.traduire(p)); d = []
        if cmd == "debug.chain_audit": a, b = (json.loads(re.sub(r"\b[0-9A-F]{8}\b(?!-)", "x", json.dumps(x))) for x in (a, b))     # des identifiants coupés
        if a.get("locks"): a["locks"].sort(key=lambda v: self.vers.get(v["editor"], ""))     # rangés par identifiant, donc au hasard
        fa, fb = (x.ask("project.get_state") for x in self.apps)
        if not sain(fb): d.append("projet: un bac n'a plus la forme de sa définition (app Rust)")
        elif not sain(fa): return a, None
        for q, x, y in (("réponse", a, b), ("projet", fa, fb)):
            x, y = self.neutre(x), self.neutre(y); self.marier(x, y, q, d)
            d += diff(json.loads(UUID.sub(lambda m: self.vers.get(m[0], m[0]), json.dumps(x))), y, q)
            if TRACE and d: [print("   ", n, [resume(o.get("plugins") or []) for o in z.get("items", [])], [resume(k["plugins"]) for k in z.get("fxLinks", [])]) for n, z in (("S", x), ("R", y)) if q == "projet"]
        # L'app Swift ne voit pas qu'une carte est dans un bac quand une branche les sépare.
        return a, [x for x in d if not re.search(r"^réponse/(definition: '\(rien\)' \||cards/\d+/(in_fx_block|greyed): False \| True)", x)]


def resume(l): return " ".join(p["name"][:6] + (str([resume(v) for v in p["rack"]["voices"]]) if p.get("rack") else "") + ("{%s}" % resume(p["fxBlock"]["plugins"]) if p.get("fxBlock") else "") + ("" if p["isEnabled"] else "-") for p in l)


def sain(p):
    """Chaque bac attaché a la forme de sa définition. Un geste de l'app Swift sur une branche DANS un bac peut l'oublier (⌘D) : l'app Rust non."""
    forme = lambda l, n: [(x.get(n), [forme(v, n) for v in (x.get("rack") or {}).get("voices", [])]) for x in l]; defs = {k["id"]: forme(k["plugins"], "id") for k in p.get("fxLinks", [])}
    def voir(x):
        if isinstance(x, list): return all(map(voir, x))
        if not isinstance(x, dict): return True
        b = x.get("fxBlock"); return (not b or b.get("isDetached") or forme(b["plugins"], "linkGroupID") == defs.get(b["linkID"])) and all(voir(v) for k, v in x.items() if k != "fxLinks")
    return voir(p)


def feuilles(l):
    for p in l:
        if p.get("channel_pick") or p.get("send_marker"): continue
        dedans = (p.get("voices") or []) + ([p["plugins"]] if p.get("plugins") is not None else [])
        if p.get("voices") is None and p.get("plugins") is None: yield p["id"]
        for s in dedans: yield from feuilles(s)


def blocs(l):
    for p in l:
        if p.get("voices") is not None: yield p["id"], len(p["voices"])
        for s in (p.get("voices") or []) + [p.get("plugins") or []]: yield from blocs(s)


def decor(f, r):
    """Un projet neuf : deux objets, un clip MIDI, un groupe audio, un groupe MIDI, un aux et un envoi, un stem."""
    f("project.new"); un = f("object.add", path=SON, lane=0)["id"]; deux = f("object.add", path=SON, lane=1)["id"]
    notes = [f("midi.create_clip", start=i * 5, end=i * 5 + 4, lane=2)["id"] for i in range(3)]
    trois = f("object.add", path=SON, lane=3)["id"]; g = f("group.create", ids=[trois])["id"]; gm = f("group.create", ids=[notes[1]])["id"]
    aux = f("aux.create", start=0, end=8, lane=8)["id"]; f("send.create", **{"from": un, "to": aux}); f("send.set_position", **{"from": un, "to": aux})
    stem = f("stem.add", name="a")["id"]; f("selection.clear")
    envois = f("send.list", **{"id": un}); boite = next((m for m in UUID.findall(json.dumps([e.get("chain_host") for e in envois.get("sends", [])]))), None)
    hotes = [un, deux, notes[0], notes[2], gm, aux, stem, boite]
    for h in hotes + [un, un, notes[0], stem, gm]:
        for _ in range(r.randint(0, 3)): f("plugin.add", host=h, identifier=r.choice(EFFETS), format="TracktionInternal")
        if r.random() < .3: f("plugin.add", host=h, identifier=MONO)
    for h in (un, notes[0], gm, stem): f("plugin.branch", host=h, **r.choice([{}, {"series": "root", "at": 0}]))
    for h in (notes[0], gm):
        for _ in range(r.randint(1, 3)): f("instrument.add", id=h, identifier=r.choice(INSTRUMENTS))
    return hotes + [g], [notes[0], notes[2], g, gm]


def geste(r, deux, hotes, joueurs):
    """Le suivant, d'après ce que l'app Swift montre."""
    voir = lambda h: deux.apps[0].ask("plugin.list", host=h)
    h, v = r.choice(hotes), r.choice(hotes); l = voir(h); c, ins = l.get("plugins") or [], l.get("instruments") or []
    f = list(feuilles(c)) or [INTRUS]; b = list(blocs(c)); cv = voir(v).get("plugins") or []; bv = list(blocs(cv))
    some = lambda: r.sample(f, r.randint(1, min(3, len(f))))
    def serie(bl, ch):
        if bl and r.random() < .6:
            i, n = r.choice(bl); return dict(series={"voice": i, "index": r.randint(0, n if r.random() < .1 else n - 1)}, **({"at": r.randint(0, 2)} if r.random() < .6 else {}))
        return dict(series="root", **({"at": r.randint(0, len(ch))} if r.random() < .7 else {}))
    mode = lambda: {"mode": r.choice(["move", "copy", "move", "copy_command"])} if r.random() < .8 else {}
    nomme = lambda: {"plugins": some()} if r.random() < .5 else {"plugin": r.choice(f)}
    bloc = r.choice(b) if b else (INTRUS, 1); j = r.choice(joueurs); ij = [p["id"] for p in voir(j).get("instruments") or []] or [INTRUS]
    liens = deux.apps[0].ask("fxlink.list").get("links") or []; l = r.choice(liens) if liens else {}; lk = l.get("id", INTRUS); m = [(x["host"], x["block"]) for k in liens for x in k["members"]]
    hb, bac = r.choice(m) if m else (h, INTRUS); les_def = list(feuilles(l.get("plugins") or [])) or [INTRUS]; d = r.choice(les_def); ici = {"host": hb, "block": bac}
    if r.random() < CANAUX:
        hc = r.choice([h, h, hb]); tous = list(feuilles(voir(hc).get("plugins") or [])) or [INTRUS]; x = r.choice(tous + tous + [INTRUS] + ij); lui = {"host": hc, "plugin": x}; db = lambda: r.choice([0, -3, 1.5, 7.126, 30, -24])
        k = r.choice(deux.apps[0].ask("chain.cables", host=hc).get("cables") or [{"series": "root", "index": 0}]); ce = lambda c: ("chain.set_cable", dict(host=hc, series=k["series"], index=k["index"] + (r.random() < .1) * 9, choice=c))
        cle = r.choice(hotes + [INTRUS, None]); gains = {n: db() for n in ("input", "output", "compensation") if r.random() < .6}
        return r.choice([
            *[lambda: ce(r.choice(["stereo", "left", "right", "sum"]))] * 6, lambda: ce("x"), lambda: ("chain.cables", dict(host=hc)), lambda: ("chain.cables", dict(host=h)),
            *[lambda: ("plugin.add", dict(host=hc, identifier=MONO))] * 2, *[lambda: ("plugin.remove", lui)] * 2, *[lambda: ("plugin.set_mono_fold", dict(lui, fold=r.choice(["left", "right", "sum", "x"])))] * 3,
            lambda: ("plugin.channel_layouts", lui), *[lambda: ("plugin.set_channel_layout", dict(lui, variant=r.choice(["mono", "stereo", "mono_stereo", "x"])))] * 3,
            lambda: ("plugin.sidechain_sources", lui), *[lambda: ("plugin.set_sidechain", dict(lui, source=cle))] * 3, lambda: ("debug.plugin_buses", dict(plugin=x)),
            lambda: ("plugin.trims", dict(plugin=x)), *[lambda: ("plugin.set_trims", dict(plugin=x, **gains))] * 2, lambda: ("plugin.nudge_trims", dict(plugin=x, delta=db())), lambda: ("plugin.loudness", dict(plugin=x)), lambda: ("plugin.gain_match", dict(plugin=x)),
            lambda: ("debug.engine_chain", dict(id=hc)), lambda: ("debug.chain_audit", dict(host=hc)), lambda: ("debug.send_marker_audit", {}), lambda: ("plugin.latency", lui), lambda: ("stem.latency", dict(stem=hc)),
            lambda: ("plugin.editor_lock", dict(editor=x, locked=r.random() < .7, **({"x": 3, "y": 4.5} if r.random() < .8 else {}))), lambda: ("plugin.editor_locks", {}), lambda: ("plugin.level", lui), lambda: ("debug.escape", dict(windows_open=r.random() < .5))])()
    if r.random() < LIENS:
        dans = list(feuilles(voir(hb).get("plugins") or [])) or [INTRUS]; seuls = [p["id"] for p in c if not p.get("voices") and p.get("plugins") is None] or [INTRUS]
        return r.choice([
            lambda: ("fxlink.create", dict(host=h, plugins=r.sample(seuls, r.randint(1, min(3, len(seuls)))), **({"name": r.choice(["x", " y ", ""])} if r.random() < .3 else {}))), lambda: ("fxlink.create", dict(host=h, plugins=some())),
            lambda: ("fxlink.create", dict(objects=r.sample(hotes, 3))), lambda: ("debug.fxlink_create_empty", dict(host=h, **r.choice([{}, {"index": 1}, {"block": bac}]))),
            lambda: ("fxlink.attach", dict(link=lk, host=h, **r.choice([{}, {"index": r.randint(0, 3)}]))), lambda: ("fxlink.attach", dict(link=lk, host=h)), lambda: ("fxlink.attach", dict(link=lk, host=v)),
            lambda: ("fxlink.detach", ici), lambda: ("fxlink.reattach", ici), lambda: ("fxlink.reattach", ici), lambda: ("fxlink.release", ici), lambda: ("fxlink.remove_block", ici), lambda: ("fxlink.move_block", dict(ici, index=r.randint(0, 4))),
            lambda: ("fxlink.set_local_output", dict(ici, enabled=r.random() < .5, **({"gain_db": 1} if r.random() < .1 else {}))), lambda: ("fxlink.get", dict(link=lk)), lambda: ("fxlink.divergences", {}), lambda: ("fxlink.repair_divergences", {}),
            lambda: ("fxlink.delete", dict(link=lk)) if r.random() < .3 else ("fxlink.list", {}), lambda: ("fxlink.remove_everywhere", dict(link=lk)) if r.random() < .3 else ("fxlink.list", {}),
            lambda: ("fxlink.rename", dict(link=lk, name=r.choice(["n", "  m", ""]))), lambda: ("fxlink.set_color", dict(link=lk, color_index=r.choice([3, 3, 99]))), lambda: ("fxlink.set_enabled", dict(link=lk, enabled=r.random() < .5)),
            lambda: ("fxlink.add_plugin", dict(link=lk, identifier=r.choice(EFFETS), format="TracktionInternal", **r.choice([{}, {"index": r.randint(0, 3)}]))), lambda: ("fxlink.add_plugin", dict(link=lk, from_host=h, from_plugin=r.choice(f))),
            lambda: ("fxlink.remove_plugin", dict(link=lk, plugin=d)), lambda: ("fxlink.move_plugin", dict(link=lk, plugin=d, index=r.randint(0, 4))), lambda: ("fxlink.set_plugin_enabled", dict(link=lk, plugin=d, enabled=r.random() < .5)),
            lambda: ("plugin.set_param", dict(plugin=r.choice(dans), index=r.randint(0, 2), value=round(r.random(), 3))), lambda: ("synoptic.cards", dict(host=h)), lambda: ("plugin.link_overlay", dict(plugin=r.choice(dans))),
            lambda: ("plugin.drop_at", {"from": hb, "host": v, "plugin": bac, **mode(), "series": "root"}), lambda: ("plugin.drop", {"from": hb, "to": v, "plugin": bac, **mode()}), lambda: ("plugin.drop_at", {"from": hb, "host": hb, "plugin": bac, **mode(), "series": "root", "at": r.randint(0, 4)}),
            *[lambda: ("plugin.drop_at", {"from": h, "host": hb, **nomme(), "series": {"block": bac}, **({"at": r.randint(0, 3)} if r.random() < .6 else {}), **mode(), "dry_run": r.random() < .2})] * 4,
            *[lambda: ("plugin.drop_at", {"from": hb, "host": hb, "plugin": r.choice(dans), "series": r.choice(["root", {"block": bac}]), "at": r.randint(0, 3), **mode()})] * 2,
            lambda: ("plugin.drop_at", {"from": hb, "host": hb, "plugins": r.sample(dans, min(2, len(dans))), "series": "root", "at": r.randint(0, 3), **mode()}),
            lambda: ("plugin.remove", dict(host=hb, plugin=r.choice(dans))), lambda: ("plugin.toggle", dict(host=hb, plugin=r.choice(dans))), lambda: ("plugin.branch", dict(host=hb, plugin=r.choice(dans))),
            lambda: ("plugin.add_gain_stage", dict(host=hb, face="gain", gain_db=-3.5, series={"block": bac}))])()
    return r.choice([
        lambda: ("plugin.add", dict(host=h, identifier=r.choice(EFFETS), format="TracktionInternal")), lambda: ("plugin.add", dict(host=h, identifier=r.choice(EFFETS), format="TracktionInternal")),
        lambda: ("plugin.add_gain_stage", dict(host=h, face=r.choice(["gain", "gain_pan_mute"]), gain_db=r.choice([0, -3.5]), **({"series": {"voice": {"block": bloc[0], "index": 0}}} if b and r.random() < .5 else {}))),
        lambda: ("plugin.remove", dict(host=h, plugin=r.choice(f))), lambda: ("plugin.toggle", dict(host=h, plugin=r.choice(f))),
        lambda: ("plugin.move", {"from": h, "to": v, **nomme()}), lambda: ("plugin.copy", {"from": h, "to": v, **nomme()}),
        lambda: ("plugin.drop", {"from": h, "to": v, **nomme(), **mode()}), lambda: ("plugin.drop_at", {"from": h, "host": h, **nomme(), **serie(b, c), **mode()}),
        lambda: ("plugin.drop_at", {"from": h, "host": h, "plugin": r.choice(f), **serie(b, c), **mode()}),
        lambda: ("plugin.drop_at", {"from": h, "host": v, **nomme(), **serie(bv, cv), **mode(), "dry_run": r.random() < .3}),
        lambda: ("plugin.branch", dict(host=h, plugin=r.choice(f))), lambda: ("plugin.branch", dict(host=h, **serie(b, c))), lambda: ("plugin.branch", dict(host=h)),
        lambda: ("plugin.set_voice", dict(host=h, block=bloc[0], voice=r.randint(0, bloc[1] - 1), **r.choice([{"gain_db": r.choice([-6, 2.25, 40])}, {"muted": r.random() < .5}, {"remove": True}, {"gain_db": -2, "muted": True}, {}]))),
        lambda: ("plugin.set_voice", dict(host=h, block=bloc[0], voice=r.randint(0, bloc[1]), remove=True)),
        lambda: ("plugin.select", dict(host=h, plugins=some(), mode=r.choice(["replace", "add", "toggle"]))), lambda: ("plugin.select", dict(host=h, plugins=f)), lambda: ("plugin.selection", {}),
        lambda: ("plugin.remove_selected", {}), lambda: ("plugin.toggle_selected", {}), lambda: ("plugin.duplicate_selected", {}), lambda: ("plugin.copy_selected", {}), lambda: ("plugin.paste", {}), lambda: ("plugin.paste", dict(host=v)),
        lambda: (r.choice(["edit.copy", "edit.cut", "edit.paste"]), {}), lambda: ("plugin.deselect", {}),
        lambda: ("instrument.set", dict(id=j, identifier=r.choice(INSTRUMENTS), **({"branch": r.randint(0, 3)} if r.random() < .3 else {}))), lambda: ("instrument.add", dict(id=j, identifier=r.choice(INSTRUMENTS))),
        lambda: ("instrument.list", dict(id=r.choice(hotes))), lambda: ("instrument.toggle", dict(id=j, plugin=r.choice(ij))), lambda: ("instrument.remove", dict(id=j, **({"plugin": r.choice(ij)} if r.random() < .7 else {}))),
        lambda: ("plugin.drop", {"from": j, "plugin": r.choice(ij), "to": r.choice(joueurs + [v]), **mode()}), lambda: ("plugin.drop", {"from": j, "plugin": r.choice(ij), "to": r.choice(joueurs), **mode()}), lambda: ("plugin.list", dict(host=h)),
        lambda: ("edit.undo", {}), lambda: ("edit.undo", {}), lambda: ("edit.redo", {})])()


def main():
    tirages = int(sys.argv[3]) if sys.argv[3:] else 20; premier = int(sys.argv[4]) if sys.argv[4:] else 0
    swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); faux = gestes = 0; vues = set(); casses = {}
    try:
        for a in (swift, rust): a.ask("job.wait", id=a.ask("plugin.scan")["job_id"], timeout_ms=90000)
        for graine in range(premier, premier + tirages):
            r = random.Random(graine); deux = Deux(swift, rust)
            def f(cmd, **p):
                a, d = deux.faire(cmd, **p)
                if d and cmd not in ("project.new",): print("  décor %s : %s" % (cmd, d[:4]))
                return a
            hotes, joueurs = decor(f, r); pas = 0; prof = swift.ask("app.info").get("undo_depth", 0)
            for i in range(60):
                cmd, p = geste(r, deux, hotes, joueurs)
                if cmd == "edit.undo" and pas < 1: continue                              # le décor reste
                pas += {"edit.undo": -1, "edit.redo": 0}.get(cmd, 0)
                if cmd not in vues: vues.add(cmd); [print("  help %s %s" % (cmd, x)) or (faux := faux + 1) for x in diff(swift.ask("help", name=cmd), rust.ask("help", name=cmd))]
                a, d = deux.faire(cmd, **p); gestes += 1
                if d is None: casses[cmd] = casses.get(cmd, 0) + 1; break
                if cmd not in ("edit.undo", "edit.redo"): pas += swift.ask("app.info").get("undo_depth", 0) > prof
                prof = swift.ask("app.info").get("undo_depth", 0)
                if TRACE: print(i, cmd, json.dumps(p)[:160], a.get("error"))
                if d:
                    faux += 1; print("tirage %d, geste %d : %s %s → %s" % (graine, i, cmd, json.dumps(p)[:330], a.get("error"))); [print("      " + x) for x in d[:6]]; break
    finally: swift.stop(); rust.stop()
    if casses: print("  cassés par l'app Swift seule :", casses)
    print("TOUT PAREIL, %d gestes" % gestes if not faux else "%d différences, %d gestes" % (faux, gestes)); sys.exit(bool(faux))


if __name__ == "__main__": main()
