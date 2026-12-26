#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Classe les méthodes publiques d'OBJEngineCore par famille, avec ce qu'elles touchent de Tracktion.

    ./surface.py --out DIR      -> surface.json, surface.md

Lecture STATIQUE : corps de chaque méthode + fermeture des appels internes ([self ...] et fonctions du .mm),
limitée à 3 niveaux. « direct » = types te:: nommés dans le corps ; « via » = par les fonctions appelées.
« auto » n'est pas résolu : un type reçu par auto n'est pas compté (les nombres sont des planchers).
"""
import argparse, collections, json, os, re
R = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
H = open(R + "/objekat/OBJEngineCore.h").read(); M = open(R + "/objekat/OBJEngineCore.mm").read()
FAM = [
 ("ARA", r"ARA|(^|[a-z])ara[A-Z]"), ("Diagnostic et sondes", r"debug|diagnos|audioProbe|XRun|parallelismCensus|EngineLayout|Report|Counters|foreignPlugin|linkStateDebug|engineChain|chainLayout"),
 ("Export et rendus", r"[eE]xport|render|Render"),
 ("MIDI : entrée, sortie, contrôle", r"midiInput|MidiInput|midiOutput|MidiOutput|MidiToOutput|ControlMidi|controlMidi|VirtualMidi|virtualMidi|KeyboardNote|LiveRecordMidi|midiZones|MidiZones"),
 ("Enregistrement, entrées, monitoring", r"[rR]ecord(?!er)|[iI]nput(?!Db|Watch|sFailure)|inputsFailure|InputHost|monitored|Monitored"),
 ("Périphérique audio", r"Device|SampleRate|BufferSize|AudioDisabled|VirtualAudio|virtualAudio"),
 ("Fenêtres de plugin", r"[eE]ditor(?!Param)|KeyFallback"),
 ("Automation", r"utomation"),
 ("FX link (état partagé)", r"[lL]ink|ConsolidateEdit|TouchWatch"),
 ("Sidechain, envois, aux", r"^(?!compileUserRack).*([bB]ridge|[sS]idechain|[aA]ux|[sS]end|WetOnly)"),
 ("Plugins : chaîne, état, paramètres", r"[pP]lugin|Rack|VoiceGain|Instrument|ProbeBypass|LayoutVariant"),
 ("Stems et master", r"[sS]tem|[mM]aster"), ("Groupes", r"[gG]roup"),
 ("Clips MIDI", r"[mM]idi"), ("Transport, boucle, tempo", r"^(play|stop|seekTo|current|isCurrently)|Loop(Region|From|State)?|Tempo|TimeSig|videoClock"),
 ("Cycle de vie du graphe", r"BulkLoad|PlaybackEdit|Parked|StalePlayback|AudioReaders"),
 ("Clips audio", r"."),
]
def body(src, i):
    d = 0; j = src.index("{", i); k = j
    while k < len(src):
        c = src[k]
        if src.startswith("//", k): k = src.index("\n", k); continue
        if src.startswith("/*", k): k = src.index("*/", k) + 2; continue
        if c == '"':
            k += 1
            while src[k] != '"': k += 2 if src[k] == "\\" else 1
        elif c == "'" and re.match(r"'(\\.|[^\\])'", src[k:k + 4]): k += 3 if src[k + 1] == "\\" else 2
        elif c == "{": d += 1
        elif c == "}":
            d -= 1
            if d == 0: return src[j:k + 1], k + 1
        k += 1
    return src[j:], len(src)
def sel(sig):
    s = re.sub(r"\([^()]*(\([^()]*(\([^()]*\)[^()]*)*\)[^()]*)*\)", " ", sig); s = re.sub(r"NS_SWIFT_NAME.*", "", s)
    p = re.findall(r"(\w+)\s*:", s); return ":".join(p) + ":" if p else re.sub(r"[-+\s]", "", s.split("NS_")[0])
def first(s): return s.split(":")[0]
pub = []
for m in re.finditer(r"^[-+]\s*\([\s\S]*?;", H, re.M):
    s = sel(re.sub(r"//.*", "", m[0]).rstrip(";"))
    if s not in pub: pub.append(s)
impl = {}
for m in re.finditer(r"^[-+]\s*\([^;{]*?\{", M, re.M):
    b, _ = body(M, m.end() - 1); impl[sel(re.sub(r"//.*", "", m[0][:-1]))] = b
func = {}
for m in re.finditer(r"^(?:static |inline |\[\[[^\]]*\]\] )*[\w:<>*&, ]+?[ *&](\w+)\s*\([^;{}]*\)\s*(?:noexcept\s*)?\{", M, re.M):
    if m[1] not in ("if", "for", "while", "switch"): func[m[1]] = body(M, m.end() - 1)[0]
clean = lambda b: re.sub(r'"(\\.|[^"\\])*"', '""', re.sub(r"//.*|/\*[\s\S]*?\*/", "", b))
TE = re.compile(r"\bte::(?:engine::|graph::)?([A-Z]\w+)")
def calls(b):
    out = {("m", s) for s in impl for _ in [0] if first(s) in b and re.search(r"\[self\s+%s\b" % re.escape(first(s)), b)}
    return out | {("f", f) for f in func if re.search(r"\b%s\s*\(" % re.escape(f), b)}
memo = {}
def cc(k):
    if k not in memo: memo[k] = calls(clean(impl[k[1]] if k[0] == "m" else func[k[1]]))
    return memo[k]
rows = []
for s in pub:
    fam = next(n for n, r in FAM if re.search(r, s)); b = impl.get(s)
    if b is None: rows.append(dict(sel=s, fam=fam, missing=True)); continue
    seen, front = {("m", s)}, {("m", s)}
    for _ in range(3): front = {c for k in front for c in cc(k)} - seen; seen |= front
    direct = set(TE.findall(clean(b)))
    via = set().union(*[set(TE.findall(clean(impl[k[1]] if k[0] == "m" else func[k[1]]))) for k in seen]) - direct
    n = lambda x: len([l for l in clean(x).split("\n") if l.strip()])
    rows.append(dict(sel=s, fam=fam, lines=n(b), direct=sorted(direct), via=sorted(via), helpers=len(seen) - 1,
                     edit=bool(re.search(r"_edit\b|\btransport\b|IDs::", clean(b)))))
a = argparse.ArgumentParser(); a.add_argument("--out", required=True); o = a.parse_args(); os.makedirs(o.out, exist_ok=True)
json.dump(rows, open(o.out + "/surface.json", "w"), indent=1)
L = ["%d méthodes publiques, %d implémentées" % (len(rows), sum("lines" in r for r in rows)), "",
     "| Famille | Méthodes | Lignes | Touchent Tracktion (direct) | Types te:: les plus cités |", "|---|---|---|---|---|"]
for f in sorted({r["fam"] for r in rows}, key=lambda f: -sum(r.get("lines", 0) for r in rows if r["fam"] == f)):
    rs = [r for r in rows if r["fam"] == f]; c = collections.Counter(t for r in rs for t in r.get("direct", []) + r.get("via", []))
    L.append("| %s | %d | %d | %d | %s |" % (f, len(rs), sum(r.get("lines", 0) for r in rs), sum(bool(r.get("direct") or r.get("edit")) for r in rs), ", ".join(t for t, _ in c.most_common(7))))
print("\n".join(L)); open(o.out + "/surface.md", "w").write("\n".join(L))
print("absentes:", [r["sel"] for r in rows if r.get("missing")])
reach = {}
for r in rows: 
    todo = [("m", r["sel"])]; seen = set(todo)
    while todo:
        for c in cc(todo.pop()):
            if c not in seen: seen.add(c); todo.append(c)
    for k in seen: reach.setdefault(k, set()).add(r["fam"])
code = lambda x: len([l for l in clean(x).split("\n") if l.strip()])
size = lambda k: code(impl[k[1]] if k[0] == "m" else func[k[1]])
print("lignes de code du .mm :", code(M), "| méthodes publiques :", sum(r["lines"] for r in rows),
      "| aides d'une seule famille :", sum(size(k) for k, f in reach.items() if len(f) == 1 and not (k[0] == "m" and k[1] in pub)),
      "| aides partagées :", sum(size(k) for k, f in reach.items() if len(f) > 1 and not (k[0] == "m" and k[1] in pub)))
print("fonctions", len(func), "méthodes .mm", len(impl))
