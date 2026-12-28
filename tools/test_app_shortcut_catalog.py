#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""STATIC test of the shortcut catalogue (docs/plan_midi_mapping.md, increment 8): nothing is launched, the sources are READ.

What it asserts, so that a shortcut added tomorrow cannot silently take a key a user mapping already owns:
  1. every physical key code of `handleKeyDown`'s `switch event.keyCode` (TimelineKeyHandler) is named by an entry of
     `AppShortcutCatalog.declared`;
  2. every letter / symbol of its `switch typedKey` is named by an entry too;
  3. every `.keyboardShortcut(...)` of `objekatApp.swift` (the menu) is declared;
  4. every `labelKey` the declaration uses exists in `Localizable.xcstrings` with fr + en + es;
  5. the declaration's ids are unique.

    python3 tools/test_app_shortcut_catalog.py        (from the repository root; exit 0 = every assertion passes)
"""
import json, os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OBJ = os.path.join(ROOT, "objekat")
FAILS, TOTAL = [], [0]


def check(label, ok, detail=""):
    TOTAL[0] += 1
    print(("  ok   " if ok else "  FAIL ") + label + ("" if ok else "   " + str(detail)))
    if not ok:
        FAILS.append(label)


def read(*p):
    with open(os.path.join(OBJ, *p), encoding="utf-8") as f:
        return f.read()


catalog_src = read("Shared", "AppShortcutCatalog.swift")
handler_src = read("Timeline", "TimelineKeyHandler.swift")
app_src = read("App", "objekatApp.swift")

# ── The declaration ────────────────────────────────────────────────────────────────────────────────────────────────
consts = {}
for m in re.finditer(r"private static let ([^\n]+)", catalog_src):
    for name, val in re.findall(r"(\w+): UInt16 = (\d+)", m.group(1)):
        consts[name] = int(val)
digits = [int(x) for x in re.search(r"static let digitKeyCodes: \[UInt16\] = \[([^\]]+)\]", catalog_src).group(1).split(",")]
keypad = [int(x) for x in re.search(r"static let keypadDigitKeyCodes: \[UInt16\] = \[([^\]]+)\]", catalog_src).group(1).split(",")]

declared_codes, declared_chars, ids, label_keys = set(), set(), [], set()
for m in re.finditer(r'^\s+add\("([^"]+)", \.(keyCode|char)\(([^)]*)\), .*?, "([A-Za-z.]+)", "[a-z]+"', catalog_src, re.M):
    ids.append(m.group(1)); label_keys.add(m.group(4))
    arg = m.group(3).strip()
    if m.group(2) == "keyCode":
        declared_codes.add(consts[arg] if arg in consts else int(arg) if arg.isdigit() else None)
    else:
        declared_chars.add(arg.strip('"'))
# the loops over the digit keys
if "for code in digitKeyCodes + keypadDigitKeyCodes" in catalog_src:
    declared_codes.update(digits + keypad)
    ids += ["tool.stemAssign.%d" % c for c in digits + keypad] + ["menu.goToTab.%d" % c for c in digits + keypad]
    label_keys.update(["shortcut.tool.stemAssign", "menu.window.goToTab"])
declared_codes.discard(None)

print("\n── the declaration ─────────────────────────────────────────────────────────────────────────")
check("the declaration is not empty", len(ids) > 60, len(ids))
check("ids are unique", len(set(ids)) == len(ids), sorted({i for i in ids if ids.count(i) > 1}))

# ── 1. the key codes of handleKeyDown ──────────────────────────────────────────────────────────────────────────────
print("\n── handleKeyDown: physical keys ────────────────────────────────────────────────────────────")
start = handler_src.index("switch event.keyCode {")
end = handler_src.index("switch typedKey {")
body = handler_src[start:end]
codes = set()
for m in re.finditer(r"^\s{12}case ((?:\d+(?:,\s*(?://[^\n]*\n\s*)?)?)+)\s*:", body, re.M):
    codes.update(int(x) for x in re.findall(r"\d+", re.sub(r"//[^\n]*", "", m.group(1))))
check("the switch's key codes were found", len(codes) >= 12, sorted(codes))
missing = sorted(c for c in codes if c not in declared_codes)
check("every key code of `switch event.keyCode` is declared", not missing, "missing: %s" % missing)

# ── 2. the letters ─────────────────────────────────────────────────────────────────────────────────────────────────
print("\n── handleKeyDown: typed keys ───────────────────────────────────────────────────────────────")
tail = handler_src[end:]
sw_end = re.search(r"\n {16}default:|\n {12}\}\n", tail)
sw = tail[:sw_end.start()] if sw_end else tail[:6000]
chars = set()
for m in re.finditer(r'^\s{16}case ((?:"[^"]+"(?:,\s*)?)+)\s*:', sw, re.M):
    chars.update(re.findall(r'"([^"]+)"', m.group(1)))
check("the switch's typed keys were found", len(chars) >= 10, sorted(chars))
missing = sorted(c for c in chars if c not in declared_chars)
check("every typed key of `switch typedKey` is declared", not missing, "missing: %s" % missing)

# ── 3. the menu ────────────────────────────────────────────────────────────────────────────────────────────────────
print("\n── the main menu ───────────────────────────────────────────────────────────────────────────")
shortcuts = re.findall(r'\.keyboardShortcut\(([^\n]*)\)', app_src)
check("the menu's shortcuts were found", len(shortcuts) >= 15, len(shortcuts))
menu_ok = True
for s in shortcuts:
    m = re.match(r'"(.)"', s)
    if m:
        ok = m.group(1) in declared_chars
    elif s.startswith(".tab"):
        ok = 48 in declared_codes
    elif "index + 1" in s:
        ok = all(c in declared_codes for c in digits)
    else:
        ok = False
    if not ok:
        menu_ok = False
        print("       not declared: .keyboardShortcut(%s)" % s)
check("every `.keyboardShortcut` of objekatApp is declared", menu_ok)

# ── 4. the labels ──────────────────────────────────────────────────────────────────────────────────────────────────
print("\n── labels ──────────────────────────────────────────────────────────────────────────────────")
with open(os.path.join(OBJ, "Resources", "Localizable.xcstrings"), encoding="utf-8") as f:
    strings = json.load(f)["strings"]
lacking = sorted(k for k in label_keys if k not in strings)
check("every label key exists in Localizable.xcstrings", not lacking, lacking)
partial = sorted(k for k in label_keys if k in strings and not all(
    strings[k].get("localizations", {}).get(l, {}).get("stringUnit", {}).get("value") for l in ("fr", "en", "es")))
check("…with fr, en and es", not partial, partial)
for k in ("mapping.window.hint.keyTaken", "mapping.window.hint.keyReserved", "mapping.window.row.keyConflict",
          "mapping.window.row.keyReserved", "shortcut.reserved.computerKeyboard"):
    ok = k in strings and all(strings[k].get("localizations", {}).get(l, {}).get("stringUnit", {}).get("value") for l in ("fr", "en", "es"))
    check("the key's own message %s is translated" % k, ok)

# ── 5. the help of the keys (I-APP-02): every shortcut of the app is written in a cheat sheet ──────────────────────
print("\n── cheat sheets ────────────────────────────────────────────────────────────────────────────")
sheet = open(os.path.join(OBJ, "Timeline", "ShortcutCheatsheet.swift"), encoding="utf-8").read()
# The rows written by hand, each for a declared shortcut (the others are drawn from the declaration itself).
BY_HAND = {
    "shortcut.transport.pause": "cheatsheet.pauseResume", "shortcut.transport.record": "cheatsheet.record",
    "shortcut.transport.loopSelection": "cheatsheet.loopSelection", "shortcut.edit.undo": "cheatsheet.undo",
    "shortcut.edit.group": "cheatsheet.group", "shortcut.edit.rename": "cheatsheet.rename",
    "shortcut.edit.escape": "cheatsheet.edit.escape", "shortcut.nav.arrows": "cheatsheet.edit.arrows",
    "shortcut.tool.mute": "cheatsheet.volume.mute", "shortcut.tool.solo": "cheatsheet.solo.held",
    "shortcut.tool.selection": "tool.edit.help",
}
app_labels = {k for k in label_keys if k.startswith("shortcut.") and not k.startswith("shortcut.system.")}
unwritten = sorted(k for k in app_labels if 'L("%s"' % BY_HAND.get(k, "\0") not in sheet and 'declared("%s")' % k not in sheet)
check("every shortcut the app declares is in a cheat sheet", not unwritten, unwritten)
drawn = re.findall(r'declared\("([^"]+)"\)', sheet)
badly = sorted(k + "/" + l for k in drawn for l in ("fr", "en", "es")
               if not re.search(r" \([^()]+\)$", strings[k]["localizations"][l]["stringUnit"]["value"]))
check("…and a label a sheet draws ends with its keys, in the three languages", drawn and not badly, badly)

print("\n%d/%d assertions passed" % (TOTAL[0] - len(FAILS), TOTAL[0]))
if FAILS:
    print("FAILED:\n  " + "\n  ".join(FAILS))
sys.exit(1 if FAILS else 0)
