#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Tunes the reference of an OBJEKAT project by springs (docs/spec/modele/midi.md, M-MID-45).

Launched by « Tune… », in the « Tuning » menu of a clip that is the reference: a panel of three settings, and the result heard and
seen while they move. A switch gives the notes back as they were, to compare. Validate keeps the tuning, switch on or off, anything else gives everything back (the app does, whatever happens to this program).

Three forces pull on each note: every interval it sounds in, towards its just ratio; the piano; and, for a note two chords have
in common, the height it had in the one before. The heights are where they balance, never more than a quarter tone from the piano.
They are computed from the piano's, not from where the notes are: running it again adds nothing up.

Only the Python of the system is needed.
"""
import json
import math
import os
import socket
import sys

PERFECT = {0: (1, 1), 1: (16, 15), 2: (9, 8), 3: (6, 5), 4: (5, 4), 5: (4, 3), 6: (45, 32), 7: (3, 2), 8: (8, 5), 9: (5, 3), 10: (16, 9), 11: (15, 8)}
# Two sizes of the same interval: the one the rest of the chord is nearer to.
OTHER = {2: (10, 9), 10: (9, 5), 6: (64, 45)}
# How hard an interval pulls: the simpler it is, the more it is heard beating.
PULL = {0: 1.0, 1: 0.1, 2: 0.15, 3: 0.6, 4: 0.8, 5: 0.9, 6: 0.05, 7: 1.0, 8: 0.5, 9: 0.6, 10: 0.15, 11: 0.1}
# The chord of the natural seventh, over its root: the harmonics 4, 5, 6, 7 and 9.
HARMONICS = {0: (1, 1), 4: (5, 4), 7: (3, 2), 10: (7, 4), 2: (9, 8)}
TOGETHER = 0.05         # seconds: notes struck this close are one chord, and a shorter overlap is a legato
LIMIT = 0.49            # semitones from the piano, at most


def off(step, ratio):
    """How far from the piano's step the ratio lies, in semitones."""
    return 12 * math.log2(ratio[0] / ratio[1]) - step


SIZES = {k: [off(k, r) for r in ([PERFECT[k]] + ([OTHER[k]] if k in OTHER else []))] for k in PERFECT}
NATURAL = {k: off(k, r) for k, r in HARMONICS.items()}


def springs(notes, natural):
    """notes: [{"key", "start", "end", "step", "with"}]. Answers the intervals [(a, b, sizes, pull)] and the notes that two chords
    have in common [(before, after)], by index."""
    order = sorted(range(len(notes)), key=lambda i: (notes[i]["start"], notes[i]["step"]))
    intervals, common, held, previous, onset = [], [], [], [], None
    for i in order:
        n = notes[i]
        if onset is None or n["start"] > onset + TOGETHER:
            # A new chord: what sounded with the last one is what it may have in common with it.
            previous = [k for k in held if notes[k]["end"] > onset]
            held, onset = previous[:], n["start"]
        for k in held:
            overlap = min(notes[k]["end"], n["end"]) - n["start"]
            if notes[k]["key"] != n["key"] and overlap > min(TOGETHER, (n["end"] - n["start"]) / 2):
                intervals.append((k, i) + size(notes[k], n, natural))
        same = [k for k in previous if (notes[k]["step"] - n["step"]) % 12 == 0 and notes[k]["key"] != n["key"]]
        if same:
            common.append((min(same, key=lambda k: abs(notes[k]["step"] - n["step"])), i))
        held.append(i)
    return intervals, common


def size(a, b, natural):
    """The sizes the interval from `a` to `b` may take, off the piano's, and how hard it pulls."""
    pa, pb = a["step"] % 12, b["step"] % 12
    sizes, pull = SIZES[(pb - pa) % 12], PULL[(pb - pa) % 12]
    if natural:
        both = a["with"] & b["with"]
        for r in range(12):
            x, y = (pa - r) % 12, (pb - r) % 12
            if x in NATURAL and y in NATURAL and {r, (r + 4) % 12, (r + 10) % 12} <= both:
                return [NATURAL[y] - NATURAL[x]], max(pull, 0.5) if 10 in (x, y) else pull
    return sizes, pull


def chords(notes):
    """Gives each note the degrees it sounds with."""
    order, held = sorted(range(len(notes)), key=lambda i: notes[i]["start"]), []
    for n in notes:
        n["with"] = {n["step"] % 12}
    for i in order:
        n = notes[i]
        held = [k for k in held if notes[k]["end"] - n["start"] > TOGETHER]
        for k in held:
            n["with"].add(notes[k]["step"] % 12)
            notes[k]["with"].add(n["step"] % 12)
        held.append(i)


def balance(count, fixed, links, piano, start):
    """Where the springs rest. links: [(a, b, size, strength)]: b - a wants `size`. `fixed`: {index: value}. Conjugate gradients."""
    x = [fixed.get(i, start[i]) for i in range(count)]
    fixed = dict(fixed)
    for _ in range(6):
        free = [i not in fixed for i in range(count)]
        weight = [piano] * count
        for a, b, _, w in links:
            weight[a] += w
            weight[b] += w

        def pull(v, constant):
            out = [-piano * y for y in v]
            for a, b, size, w in links:
                f = w * (v[b] - v[a] - (size if constant else 0))
                out[a] += f
                out[b] -= f
            return [y if free[i] else 0.0 for i, y in enumerate(out)]

        r = pull(x, True)
        z = [y / weight[i] for i, y in enumerate(r)]
        p, rz = z[:], sum(a * b for a, b in zip(r, z))
        for _ in range(400):
            if max(map(abs, z), default=0) < 1e-6:
                break
            q = [-y for y in pull(p, False)]
            pq = sum(a * b for a, b in zip(p, q))
            if pq <= 0:
                break
            step = rz / pq
            x = [a + step * b for a, b in zip(x, p)]
            r = [a - step * b for a, b in zip(r, q)]
            z = [y / weight[i] for i, y in enumerate(r)]
            before, rz = rz, sum(a * b for a, b in zip(r, z))
            p = [a + rz / before * b for a, b in zip(z, p)]
        # Whoever went past a quarter tone stops there, and the others settle round it.
        past = [i for i in range(count) if free[i] and abs(x[i]) > LIMIT]
        if not past:
            break
        for i in past:
            fixed[i] = math.copysign(LIMIT, x[i])
            x[i] = fixed[i]
    return [min(max(y, -LIMIT), LIMIT) if i not in fixed else fixed[i] for i, y in enumerate(x)]


def tune(notes, purity, held, natural, start=None):
    """notes: [{"key", "start", "end", "height", "moves"}]; a key met twice is one note, played twice (a loop). `purity`, `held`: 0…1.
    Answers {key: height} for those that move."""
    for n in notes:
        n["step"] = int(math.floor(n["height"] + 0.5))
    keys = {}
    for n in notes:
        keys.setdefault(n["key"], len(keys))
    chords(notes)
    intervals, common = springs(notes, natural)
    var = [keys[n["key"]] for n in notes]
    steps, fixed = {}, {}
    for n in notes:
        steps[n["key"]] = n["step"]
        if not n["moves"]:
            fixed[keys[n["key"]]] = n["height"] - n["step"]
    if purity <= 0:
        return {k: float(steps[k]) for k, i in keys.items() if i not in fixed}
    strength = held / (1.02 - held)
    keep = [(var[a], var[b], 0.0, strength) for a, b in common if strength > 0]
    x = [(start or {}).get(k, 0.0) for k in keys]
    piano = max(0.002, 1 - purity)
    for turn in range(3):
        links = []
        for a, b, sizes, pull in intervals:
            i, j = var[a], var[b]
            # First what is sure; then, of two sizes, the nearest to where the rest has put it.
            if len(sizes) > 1 and turn == 0:
                continue
            links.append((i, j, min(sizes, key=lambda s: abs(s - (x[j] - x[i]))), pull * purity))
        after = balance(len(keys), fixed, links + keep, piano, x)
        done = turn > 0 and max((abs(a - b) for a, b in zip(after, x)), default=0) < 1e-5
        x = after
        if done:
            break
    return {k: steps[k] + x[i] for k, i in keys.items() if i not in fixed}


# ---------------------------------------------------------------------------------------------------------------- the panel

WORDS = {
    "en": {"title": "Tune the reference", "on": "Hear the tuning", "purity": "Purity", "held": "Held notes", "seventh": "Seventh", "natural": "Natural (7/4)",
           "classic": "Classic", "unit": "%", "none": "This clip has no note to tune.",
           "status": "{n} notes, at most {c} cents from the piano"},
    "fr": {"title": "Accorder la référence", "on": "Écouter l’accordage", "purity": "Pureté", "held": "Notes tenues", "seventh": "Septième", "natural": "Naturelle (7/4)",
           "classic": "Classique", "unit": "%", "none": "Ce clip n’a aucune note à accorder.",
           "status": "{n} notes, à {c} centièmes de demi-ton du piano au plus"},
    "es": {"title": "Afinar la referencia", "on": "Oír la afinación", "purity": "Pureza", "held": "Notas mantenidas", "seventh": "Séptima", "natural": "Natural (7/4)",
           "classic": "Clásica", "unit": "%", "none": "Este clip no tiene ninguna nota que afinar.",
           "status": "{n} notas, a {c} centésimas de semitono del piano como máximo"},
}


class Objekat:
    """The app's socket: one JSON per line."""

    def __init__(self, path):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect(path)
        self.lines, self.count = self.sock.makefile("rb"), 0

    def send(self, cmd, **params):
        self.count += 1
        self.sock.sendall(json.dumps({"id": self.count, "cmd": cmd, "params": params}).encode("utf-8") + b"\n")
        line = self.lines.readline()
        if not line:
            raise ConnectionError("the app is gone")
        answer = json.loads(line)
        if not answer.get("ok"):
            raise RuntimeError(answer.get("error"))
        return answer["result"]


def main():
    app, clip = Objekat(os.environ["OBJEKAT_SOCKET"]), os.environ["OBJEKAT_OBJECT_IDS"].split(",")[0]
    words = WORDS.get(os.environ.get("OBJEKAT_LANGUAGE", "en"), WORDS["en"])
    own = {n["id"] for n in app.send("midi.list_notes", id=clip)["notes"]}
    picked = own & set(app.send("selection.get")["selected_note_ids"]) or own

    def read():
        return [dict(key=n["id"], start=n["start"], end=n["end"], height=n["height"], moves=n["clip"] == clip and n["id"] in picked)
                for n in app.send("midi.reference_notes")["notes"]]

    if not any(n["moves"] for n in read()):
        sys.stderr.write(words["none"])
        return 1
    percent = dict(kind="number", min=0, max=100, step=1, unit=words["unit"])
    panel = app.send("extension.panel.open", title=words["title"], object=clip, remember="just-intervals.tune", controls=[
        {"id": "on", "kind": "bool", "label": words["on"], "value": True},
        dict(percent, id="purity", label=words["purity"], value=100),
        dict(percent, id="held", label=words["held"], value=50),
        {"id": "seventh", "kind": "choice", "label": words["seventh"], "value": "classic",
         "options": [{"id": k, "label": words[k]} for k in ("natural", "classic")]}])["panel_id"]
    # The panel remembers its values, and this one is for the ear: it always opens on.
    app.send("extension.panel.update", panel_id=panel, values={"on": True})
    asked, laid, rev, last, heights = None, None, 0, {}, {}
    state = app.send("extension.panel.get", panel_id=panel)
    while state["state"] in ("open", "validated"):
        values = dict(state["values"])
        on = values.pop("on") or state["state"] == "validated"
        if values != asked:
            heights = tune(read(), values["purity"] / 100.0, values["held"] / 100.0, values["seventh"] == "natural", last)
            last = {k: h - math.floor(h + 0.5) for k, h in heights.items()}
            asked = values
            most = max(map(abs, last.values()), default=0)
            app.send("extension.panel.update", panel_id=panel, status=words["status"].format(n=len(heights), c=int(round(most * 100))))
        # Without heights, the notes are back as they were before the panel.
        wanted = heights if on else {}
        if wanted != laid:
            app.send("midi.tune_notes", id=clip, heights=wanted, panel_id=panel)
            laid = wanted
        if state["state"] == "validated":
            return 0
        rev = state["rev"]
        state = app.send("extension.panel.wait", panel_id=panel, since_rev=rev, timeout_ms=5000)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (ConnectionError, BrokenPipeError):
        sys.exit(0)             # the app has quit
