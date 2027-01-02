#!/usr/bin/env python3
"""Les deux apps devant les mêmes gestes sur des chaînes de plugins : mêmes réponses, même projet après chacun (docs/portage/lot-4.md, étape C).

    memes_chaines.py APP_SWIFT APP_RUST [TIRAGES] [PREMIER]

Sur Mac, sans fenêtre ni vraie carte. La largeur choisie à la pose (monoFold) attend l'étape E. Effets d'Objekat, et deux instruments d'Apple. Chaque tirage part d'un projet neuf et fait des gestes au hasard, choisis dans ce
que l'app Swift montre ; un identifiant tiré par l'une est celui que l'autre a tiré au même endroit. TRACE=1 : dit chaque geste.
"""
import json, os, random, re, sys
import aller_retour
from aller_retour import App, diff
UUID = re.compile(r"[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}")
ICI = os.path.dirname(os.path.abspath(__file__)); SON = os.path.normpath(ICI + "/../fixtures/bip.wav"); TRACE = os.environ.get("TRACE")
EFFETS = ["4bandEq", "reverb", "delay", "compressor", "chorus", "lowpass"]; INSTRUMENTS = ["aumu,dls ,appl", "aumu,samp,appl"]; INTRUS = "000000EE-0000-4000-8000-0000000000EE"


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
            if isinstance(v, dict): return {k: sans(w) for k, w in v.items() if k not in ("colorIndex", "color_index", "sourceFile", "monoFold", "mono_fold", "path", "filePath", "modified", "name_source")}
            return [sans(w) for w in v] if isinstance(v, list) else v
        return sans(x)

    def faire(self, cmd, **p):
        """Rend la réponse de l'app Swift, et ce qui diffère."""
        a, b = self.apps[0].ask(cmd, **p), self.apps[1].ask(cmd, **self.traduire(p)); d = []
        fa, fb = (x.ask("project.get_state") for x in self.apps)
        for q, x, y in (("réponse", a, b), ("projet", fa, fb)):
            x, y = self.neutre(x), self.neutre(y); self.marier(x, y, q, d)
            d += diff(json.loads(UUID.sub(lambda m: self.vers.get(m[0], m[0]), json.dumps(x))), y, q)
        return a, d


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
    swift, rust = App(sys.argv[1], "Swift"), App(sys.argv[2], "Rust"); faux = gestes = 0; vues = set()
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
                if cmd not in ("edit.undo", "edit.redo"): pas += swift.ask("app.info").get("undo_depth", 0) > prof
                prof = swift.ask("app.info").get("undo_depth", 0)
                if TRACE: print(i, cmd, json.dumps(p)[:160], a.get("error"))
                if d:
                    faux += 1; print("tirage %d, geste %d : %s %s" % (graine, i, cmd, json.dumps(p)[:300])); [print("      " + x) for x in d[:6]]; break
    finally: swift.stop(); rust.stop()
    print("TOUT PAREIL, %d gestes" % gestes if not faux else "%d différences, %d gestes" % (faux, gestes)); sys.exit(bool(faux))


if __name__ == "__main__": main()
