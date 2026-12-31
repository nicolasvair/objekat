#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""The springs alone (`tune.py`), without the app:  python3 test_tune.py"""
import math
import sys
import time

from tune import tune

failed = 0


def check(label, ok, detail=""):
    global failed
    print("%-5s %s%s" % ("ok" if ok else "FAIL", label, "" if ok else "   %r" % (detail,)))
    failed += not ok


def cents(n, d):
    return 1200 * math.log2(n / d)


def play(chords, length=1.0, moves=lambda c, p: True, off=0.0):
    """One chord after the other: [[60, 64, 67], …]."""
    return [dict(key="%d.%d" % (c, p), start=c * length, end=(c + 1) * length, height=p + off, moves=moves(c, p)) for c, ps in enumerate(chords) for p in ps]


def between(r, a, b):
    return 100 * (r[b] - r[a])


near = lambda a, b, tol=0.6: abs(a - b) <= tol

r = tune(play([[60, 64, 67]]), 1, 0, False)
check("a triad: 5/4 and 3/2", near(between(r, "0.60", "0.64"), cents(5, 4)) and near(between(r, "0.60", "0.67"), cents(3, 2)), r)
check("... round the piano", near(sum(r.values()) * 100, 100 * (60 + 64 + 67), 1), r)
r = tune(play([[60, 63, 67]]), 1, 0, True)
check("a minor one: 6/5", near(between(r, "0.60", "0.63"), cents(6, 5)), r)
r = tune(play([[60, 64, 67, 70]]), 1, 0, True)
check("the natural seventh: 4 5 6 7", all(near(between(r, "0.60", "0.%d" % k), cents(n, 4)) for k, n in ((64, 5), (67, 6), (70, 7))), r)
r = tune(play([[60, 64, 67, 70]]), 1, 0, False)
check("the classic one is higher", near(between(r, "0.60", "0.70"), cents(9, 5), 3) or near(between(r, "0.60", "0.70"), cents(16, 9), 6), r)
r = tune(play([[60, 63, 67, 70]]), 1, 0, True)
check("a minor seventh chord keeps its own", between(r, "0.60", "0.70") > 990, r)
r = tune(play([[60, 64, 67]]), 0, 1, False)
check("no purity: the piano", r == {"0.60": 60, "0.64": 64, "0.67": 67}, r)
r = tune(play([[60, 64, 67]]), 0.5, 0, False)
check("half way: between the two", cents(5, 4) + 1 < between(r, "0.60", "0.64") < 399, r)

first = tune(play([[60, 64, 67]], off=0.0), 1, 0.5, False)
again = [dict(n, height=first[n["key"]]) for n in play([[60, 64, 67]])]
check("again: nothing adds up", all(near(100 * v, 100 * first[k], 0.01) for k, v in tune(again, 1, 0.5, False).items()))

# I vi ii V I, the comma's own loop.
pump = [[48, 60, 64, 67], [45, 60, 64, 69], [50, 57, 62, 65], [43, 59, 62, 67], [48, 60, 64, 67]]
free, held = tune(play(pump), 0.95, 0, False), tune(play(pump), 0.95, 1, False)
jump = lambda r: max(abs(between(r, "%d.%d" % (c, p), "%d.%d" % (c + 1, p))) for c in range(4) for p in pump[c] if p in pump[c + 1])
check("notes in common: free they move, fixed they hold", jump(free) > 5 and jump(held) < 0.5, (jump(free), jump(held)))
check("never past a quarter tone", all(abs(v - round(v)) <= 0.49 + 1e-9 for v in tune(play(pump * 40), 1, 1, False).values()))

r = tune(play([[60, 64, 67]], moves=lambda c, p: p == 64), 1, 0.5, False)
check("one note picked: it alone moves, on the others", list(r) == ["0.64"] and near(100 * r["0.64"], 6400 + (cents(5, 4) - 400 + cents(3, 2) - cents(6, 5) - 400) / 2, 2), r)
r = tune([dict(key="a", start=t, end=t + 0.9, height=60, moves=True) for t in range(3)] + [dict(key="b", start=t, end=t + 0.9, height=67, moves=True) for t in range(3)], 1, 1, False)
check("a loop: one height per note", near(between(r, "a", "b"), cents(3, 2)), r)
r = tune([dict(key="a", start=0, end=1.02, height=60, moves=True), dict(key="b", start=1, end=2, height=61, moves=True)], 1, 0, False)
check("a legato is no chord", near(between(r, "a", "b"), 100, 0.01), r)
check("nothing: nothing", tune([], 1, 1, True) == {})

t = time.time()
big = tune(play([[36 + (7 * c) % 12] + [48 + (k + 5 * c) % 12 for k in (0, 4, 7, 10)] for c in range(500)]), 0.9, 0.8, True)
spent = time.time() - t
check("2500 notes in under two seconds", len(big) == 2500 and spent < 2, spent)
print("%d FAIL  (%.2f s for 2500 notes)" % (failed, spent))
sys.exit(1 if failed else 0)
